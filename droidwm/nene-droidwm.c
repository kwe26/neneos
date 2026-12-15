// nene-droidwm: a Wayland compositor that runs as an X11 client and gives
// every Wayland toplevel its own X11 window.
//
// Waydroid in multi-window mode draws each Android task as an xdg_toplevel.
// This compositor creates one wlroots X11 output (= one X window) per
// toplevel, sized to it, so the NeneOS window manager (NeneLinuxSystem)
// frames, moves, snaps and closes Android apps like any other Linux app.
//
//   X window resized by the WM  -> output request_state -> xdg configure
//   client resizes itself       -> X window follows its window geometry
//   X window closed (WM_DELETE) -> output destroyed     -> xdg close
//   toplevel app_id/title       -> WM_CLASS / _NET_WM_NAME on the X window
//   request_minimize/maximize   -> WM_CHANGE_STATE / _NET_WM_STATE to the WM
//
// Android re-creates a task's toplevel when it relaunches an activity (e.g.
// after a resize); the X window waits briefly and the new toplevel with the
// same app_id takes it over, so the window doesn't jump or flicker.
//
// A headless output with the screen's size gives clients a wl_output to
// size themselves against even when no window is open.
//
// usage: nene-droidwm [-s "startup command"]   (WAYLAND_DISPLAY is exported)

#define _POSIX_C_SOURCE 200809L
#include <execinfo.h>
#include <getopt.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <time.h>
#include <unistd.h>

#include <wayland-server-core.h>
#include <xcb/xcb.h>
#include <xkbcommon/xkbcommon.h>

#define WLR_USE_UNSTABLE 1
#include <wlr/backend.h>
#include <wlr/backend/headless.h>
#include <wlr/backend/multi.h>
#include <wlr/backend/x11.h>
#include <wlr/render/allocator.h>
#include <wlr/render/wlr_renderer.h>
#include <wlr/types/wlr_compositor.h>
#include <wlr/types/wlr_data_device.h>
#include <wlr/types/wlr_keyboard.h>
#include <wlr/types/wlr_linux_dmabuf_v1.h>
#include <wlr/types/wlr_output.h>
#include <wlr/types/wlr_output_layout.h>
#include <wlr/types/wlr_pointer.h>
#include <wlr/types/wlr_presentation_time.h>
#include <wlr/types/wlr_scene.h>
#include <wlr/types/wlr_seat.h>
#include <wlr/types/wlr_single_pixel_buffer_v1.h>
#include <wlr/types/wlr_subcompositor.h>
#include <wlr/types/wlr_viewporter.h>
#include <wlr/types/wlr_xdg_shell.h>
#include <wlr/util/log.h>

#define TRACE(...) fprintf(stderr, "droidwm: " __VA_ARGS__)

struct server {
  struct wl_display *display;
  struct wl_event_loop *loop;
  struct wlr_backend *backend, *x11, *headless;
  struct wlr_renderer *renderer;
  struct wlr_allocator *allocator;
  struct wlr_scene *scene;
  struct wlr_output_layout *layout;
  struct wlr_scene_output_layout *scene_layout;
  struct wlr_xdg_shell *xdg;
  struct wlr_seat *seat;
  struct wl_list views;     // view.link
  struct wl_list frames;    // frame.link
  struct wl_list keyboards; // keyboard.link
  struct view *focused;
  struct frame *creating; // frame_create() in progress
  int next_slot;
  int screen_w, screen_h;

  xcb_connection_t *xc;
  xcb_window_t xroot;
  xcb_atom_t a_net_wm_name, a_utf8, a_wm_class, a_change_state, a_net_wm_state, a_max_v, a_max_h;

  struct wl_listener new_toplevel, new_input;
};

// An X window (wlroots X11 output). It shows one toplevel at a time and
// outlives it briefly: Android re-creates a task's toplevel when it resizes
// or relaunches an activity, and the new one takes over the same window.
struct frame {
  struct wl_list link;
  struct view *view; // NULL while orphaned
  char app_id[256];
  struct wlr_output *output;
  struct wlr_scene_output *scene_output;
  struct wlr_pointer *pointer;
  xcb_window_t xwin;
  int slot, lx;
  int find_tries;
  bool maximized; // what we last told the WM (Android windows)
  int snaps;      // snap-backs since the app's size last changed
  struct wl_event_source *resize_timer; // Android: debounced task resize
  int set_w, set_h; // last size we gave the X window ourselves
  char nonce[48];
  struct wl_event_source *find_timer, *orphan_timer;
  struct wl_listener out_frame, out_request_state, out_destroy;
  struct wl_listener ptr_motion_abs, ptr_button, ptr_axis, ptr_frame, ptr_destroy;
};

struct view {
  struct wl_list link;
  struct server *s;
  struct wlr_xdg_toplevel *toplevel;
  struct wlr_scene_tree *tree;
  struct frame *frame;
  bool mapped;
  bool android;             // Waydroid window: full-display toplevel, app in subsurfaces
  struct wlr_box last_geom; // last size we followed (geometry, or Android content box)
  struct wlr_box content;   // Android: the app's subsurfaces, in surface coordinates
  struct wl_listener commit, map, unmap, destroy, set_title, set_app_id, req_min, req_max;
};

struct keyboard {
  struct wl_list link;
  struct server *s;
  struct wlr_keyboard *kb;
  struct wl_listener key, modifiers, destroy;
};

static struct server S;
static bool multiwin;           // NENE_DROIDWM_MULTIWINDOW: Waydroid per-task toplevels
static const char *resize_cmd;  // NENE_DROIDWM_RESIZE: resizes an Android task
// -H: only host Android's main display off-screen (apps are shown by scrcpy)
static bool hidden;

static const char *app_id_of(struct view *v) {
  return v->toplevel->app_id && *v->toplevel->app_id ? v->toplevel->app_id : "waydroid";
}

// ------------------------------------------------------------------ X11 side

static xcb_atom_t atom(const char *name) {
  xcb_intern_atom_reply_t *r =
      xcb_intern_atom_reply(S.xc, xcb_intern_atom(S.xc, 0, strlen(name), name), NULL);
  xcb_atom_t a = r ? r->atom : XCB_ATOM_NONE;
  free(r);
  return a;
}

static bool window_has_name(xcb_window_t w, const char *name) {
  xcb_get_property_reply_t *r = xcb_get_property_reply(
      S.xc, xcb_get_property(S.xc, 0, w, S.a_net_wm_name, S.a_utf8, 0, 64), NULL);
  bool ok = r && xcb_get_property_value_length(r) == (int)strlen(name) &&
            memcmp(xcb_get_property_value(r), name, strlen(name)) == 0;
  free(r);
  return ok;
}

static xcb_window_t find_window(xcb_window_t parent, const char *name, int depth) {
  xcb_query_tree_reply_t *t = xcb_query_tree_reply(S.xc, xcb_query_tree(S.xc, parent), NULL);
  if (!t) return 0;
  xcb_window_t *kids = xcb_query_tree_children(t);
  int n = xcb_query_tree_children_length(t);
  xcb_window_t found = 0;
  for (int i = n - 1; i >= 0 && !found; i--)
    if (window_has_name(kids[i], name)) found = kids[i];
  for (int i = n - 1; i >= 0 && !found && depth > 0; i--) found = find_window(kids[i], name, depth - 1);
  free(t);
  return found;
}

// Push title and WM_CLASS ("waydroid.<package>") to the frame's X window.
static void apply_x11_props(struct frame *f) {
  if (!f->xwin || !f->view) return;
  struct wlr_xdg_toplevel *t = f->view->toplevel;
  const char *title = t->title && *t->title ? t->title : "Android app";
  if (strcmp(app_id_of(f->view), "Waydroid") == 0) title = "Android";
  const char *app = app_id_of(f->view);
  xcb_change_property(S.xc, XCB_PROP_MODE_REPLACE, f->xwin, S.a_net_wm_name, S.a_utf8, 8, strlen(title), title);
  xcb_change_property(S.xc, XCB_PROP_MODE_REPLACE, f->xwin, XCB_ATOM_WM_NAME, XCB_ATOM_STRING, 8, strlen(title), title);
  char cls[512];
  int n = snprintf(cls, sizeof cls, "%s%c%s", app, 0, app);
  xcb_change_property(S.xc, XCB_PROP_MODE_REPLACE, f->xwin, XCB_ATOM_WM_CLASS, XCB_ATOM_STRING, 8, n + 1, cls);
  // wlroots gives its windows an invisible cursor (it expects to draw one);
  // inherit the desktop's cursor instead.
  uint32_t none = XCB_NONE;
  xcb_change_window_attributes(S.xc, f->xwin, XCB_CW_CURSOR, &none);
  xcb_flush(S.xc);
}

static void send_root_message(xcb_window_t w, xcb_atom_t type, uint32_t d0, uint32_t d1, uint32_t d2) {
  xcb_client_message_event_t ev = {0};
  ev.response_type = XCB_CLIENT_MESSAGE;
  ev.format = 32;
  ev.window = w;
  ev.type = type;
  ev.data.data32[0] = d0;
  ev.data.data32[1] = d1;
  ev.data.data32[2] = d2;
  xcb_send_event(S.xc, 0, S.xroot, XCB_EVENT_MASK_SUBSTRUCTURE_REDIRECT | XCB_EVENT_MASK_SUBSTRUCTURE_NOTIFY,
                 (const char *)&ev);
  xcb_flush(S.xc);
}

static void frame_sync_maximized(struct frame *f);

static int find_timer_cb(void *data) {
  struct frame *f = data;
  f->xwin = find_window(S.xroot, f->nonce, 2);
  if (f->xwin) {
    apply_x11_props(f);
    frame_sync_maximized(f);
  } else if (++f->find_tries < 100) {
    wl_event_source_timer_update(f->find_timer, 10);
  } else {
    wlr_log(WLR_ERROR, "no X window found for %s", f->nonce);
  }
  return 0;
}

// ------------------------------------------------------------------ frames

static void focus_view(struct view *v) {
  struct server *s = v->s;
  if (s->focused == v) return;
  if (s->focused) wlr_xdg_toplevel_set_activated(s->focused->toplevel, false);
  s->focused = v;
  wlr_xdg_toplevel_set_activated(v->toplevel, true);
  struct wlr_keyboard *kb = wlr_seat_get_keyboard(s->seat);
  if (kb)
    wlr_seat_keyboard_notify_enter(s->seat, v->toplevel->base->surface, kb->keycodes, kb->num_keycodes, &kb->modifiers);
}

static void pointer_detach(struct frame *f) {
  if (!f->pointer) return;
  wl_list_remove(&f->ptr_motion_abs.link);
  wl_list_remove(&f->ptr_button.link);
  wl_list_remove(&f->ptr_axis.link);
  wl_list_remove(&f->ptr_frame.link);
  wl_list_remove(&f->ptr_destroy.link);
  f->pointer = NULL;
}

static void on_ptr_motion_abs(struct wl_listener *l, void *data) {
  struct frame *f = wl_container_of(l, f, ptr_motion_abs);
  struct wlr_pointer_motion_absolute_event *e = data;
  if (!f->output || !f->view) return;
  double lx = f->lx + e->x * f->output->width, ly = e->y * f->output->height;
  double sx, sy;
  struct wlr_scene_node *node = wlr_scene_node_at(&S.scene->tree.node, lx, ly, &sx, &sy);
  struct wlr_surface *surface = NULL;
  if (node && node->type == WLR_SCENE_NODE_BUFFER) {
    struct wlr_scene_surface *ss = wlr_scene_surface_try_from_buffer(wlr_scene_buffer_from_node(node));
    if (ss) surface = ss->surface;
  }
  if (surface) {
    wlr_seat_pointer_notify_enter(S.seat, surface, sx, sy);
    wlr_seat_pointer_notify_motion(S.seat, e->time_msec, sx, sy);
  } else {
    wlr_seat_pointer_clear_focus(S.seat);
  }
}

static void on_ptr_button(struct wl_listener *l, void *data) {
  struct frame *f = wl_container_of(l, f, ptr_button);
  struct wlr_pointer_button_event *e = data;
  if (!f->view) return;
  if (e->state == WL_POINTER_BUTTON_STATE_PRESSED) focus_view(f->view);
  wlr_seat_pointer_notify_button(S.seat, e->time_msec, e->button, e->state);
}

static void on_ptr_axis(struct wl_listener *l, void *data) {
  (void)l;
  struct wlr_pointer_axis_event *e = data;
  wlr_seat_pointer_notify_axis(S.seat, e->time_msec, e->orientation, e->delta, e->delta_discrete, e->source,
                               e->relative_direction);
}

static void on_ptr_frame(struct wl_listener *l, void *data) {
  (void)l, (void)data;
  wlr_seat_pointer_notify_frame(S.seat);
}

static void on_ptr_destroy(struct wl_listener *l, void *data) {
  (void)data;
  struct frame *f = wl_container_of(l, f, ptr_destroy);
  pointer_detach(f);
}

static void pointer_attach(struct frame *f, struct wlr_pointer *p) {
  pointer_detach(f);
  f->pointer = p;
  f->ptr_motion_abs.notify = on_ptr_motion_abs;
  wl_signal_add(&p->events.motion_absolute, &f->ptr_motion_abs);
  f->ptr_button.notify = on_ptr_button;
  wl_signal_add(&p->events.button, &f->ptr_button);
  f->ptr_axis.notify = on_ptr_axis;
  wl_signal_add(&p->events.axis, &f->ptr_axis);
  f->ptr_frame.notify = on_ptr_frame;
  wl_signal_add(&p->events.frame, &f->ptr_frame);
  f->ptr_destroy.notify = on_ptr_destroy;
  wl_signal_add(&p->base.events.destroy, &f->ptr_destroy);
}

static void send_done_iter(struct wlr_surface *surface, int sx, int sy, void *data) {
  (void)sx, (void)sy;
  wlr_surface_send_frame_done(surface, data);
}

static void on_out_frame(struct wl_listener *l, void *data) {
  (void)data;
  struct frame *f = wl_container_of(l, f, out_frame);
  wlr_scene_output_commit(f->scene_output, NULL);
  struct timespec now;
  clock_gettime(CLOCK_MONOTONIC, &now);
  // Every surface of the window, not just the ones the scene sees: Waydroid
  // paces itself on its (transparent, fully covered) root surface, and
  // without its frame callback it stops presenting.
  if (f->view && f->view->mapped)
    wlr_xdg_surface_for_each_surface(f->view->toplevel->base, send_done_iter, &now);
  else
    wlr_scene_output_send_frame_done(f->scene_output, &now);
}

// After a mode change the X window's old contents are gone: draw it all again.
static void frame_repaint(struct frame *f) {
  if (f->scene_output) wlr_damage_ring_add_whole(&f->scene_output->damage_ring);
  wlr_output_schedule_frame(f->output);
}

static void frame_set_size(struct frame *f, int w, int h) {
  if (!f->output) return;
  f->set_w = w, f->set_h = h;
  if (f->output->width == w && f->output->height == h) return;
  struct wlr_output_state st;
  wlr_output_state_init(&st);
  wlr_output_state_set_custom_mode(&st, w, h, 0);
  wlr_output_commit_state(f->output, &st);
  wlr_output_state_finish(&st);
  frame_repaint(f);
}

// Ask Android to resize the frame's task to the X window's size, keeping its
// position on Android's display where it fits.
static int resize_timer_cb(void *data) {
  struct frame *f = data;
  struct view *v = f->view;
  if (!v || !v->mapped || !f->output) return 0;
  struct wlr_box g = v->toplevel->base->geometry; // Android's display
  int w = f->output->width, h = f->output->height;
  if (w > g.width) w = g.width;
  if (h > g.height) h = g.height;
  int l = v->content.x, t = v->content.y;
  if (l + w > g.width) l = g.width - w;
  if (t + h > g.height) t = g.height - h;
  if (l < 0) l = 0;
  if (t < 0) t = 0;
  if (w == v->content.width && h == v->content.height) return 0;
  char a[5][16];
  snprintf(a[0], 16, "%d", l);
  snprintf(a[1], 16, "%d", t);
  snprintf(a[2], 16, "%d", l + w);
  snprintf(a[3], 16, "%d", t + h);
  TRACE("resize task %s to %s,%s-%s,%s\n", app_id_of(v), a[0], a[1], a[2], a[3]);
  if (fork() == 0) {
    signal(SIGCHLD, SIG_DFL);
    execl("/bin/sh", "sh", "-c", resize_cmd, "sh", app_id_of(v), a[0], a[1], a[2], a[3], (char *)NULL);
    _exit(127);
  }
  return 0;
}

// The WM resized the X window: adopt the size and tell the client.
static void on_out_request_state(struct wl_listener *l, void *data) {
  struct frame *f = wl_container_of(l, f, out_request_state);
  const struct wlr_output_event_request_state *e = data;
  wlr_output_commit_state(f->output, e->state);
  frame_repaint(f);
  TRACE("frame %p resized to %dx%d by the WM\n", (void *)f, f->output->width, f->output->height);
  if (!f->view || !f->view->mapped) return;
  if (f->view->android) {
    // A configure would resize the whole Android display (every app), not
    // this task. Resize the task itself (debounced while dragging); the X
    // window then follows the app's new bounds.
    if (resize_cmd) {
      // the WM's answer to our own resize (its frame rounds or clamps):
      // not a request from the user
      if (abs(f->output->width - f->set_w) <= 24 && abs(f->output->height - f->set_h) <= 24) return;
      if (!f->resize_timer) f->resize_timer = wl_event_loop_add_timer(S.loop, resize_timer_cb, f);
      wl_event_source_timer_update(f->resize_timer, 150);
      return;
    }
    // The WM resizes the task itself (NeneOS: when a resize, snap or maximize
    // ends) and the window follows the app; until then the WM's size stands.
    // (Snapping back to the app's size fought the WM's rounding: every round
    // trip reallocated the X buffers and could leave the window blank.)
    return;
  }
  wlr_xdg_toplevel_set_size(f->view->toplevel, f->output->width, f->output->height);
}

static void frame_free(struct frame *f) {
  pointer_detach(f);
  if (f->find_timer) wl_event_source_remove(f->find_timer);
  if (f->orphan_timer) wl_event_source_remove(f->orphan_timer);
  if (f->resize_timer) wl_event_source_remove(f->resize_timer);
  wl_list_remove(&f->out_frame.link);
  wl_list_remove(&f->out_request_state.link);
  wl_list_remove(&f->out_destroy.link);
  wl_list_remove(&f->link);
  if (f->view) f->view->frame = NULL;
  free(f);
}

// The X window was closed by the WM (or the X server went away).
static void on_out_destroy(struct wl_listener *l, void *data) {
  (void)data;
  struct frame *f = wl_container_of(l, f, out_destroy);
  TRACE("frame %p closed\n", (void *)f);
  struct view *v = f->view;
  frame_free(f);
  if (v) wlr_xdg_toplevel_send_close(v->toplevel);
}

static void frame_destroy(struct frame *f) {
  struct wlr_output *o = f->output;
  frame_free(f);
  wlr_output_destroy(o);
}

static int orphan_timer_cb(void *data) {
  struct frame *f = data;
  TRACE("frame %p not re-adopted, closing\n", (void *)f);
  f->orphan_timer = NULL;
  frame_destroy(f);
  return 0;
}

static void frame_place_view(struct frame *f) {
  struct view *v = f->view;
  if (!v) return;
  // wlr_scene_xdg_surface already offsets its content by the window
  // geometry, so the tree's origin is the X window's top-left corner
  if (v->android) {
    // ... and an Android window shows only the app's box inside it
    struct wlr_box g = v->toplevel->base->geometry;
    int x = f->lx - (v->content.x - g.x), y = -(v->content.y - g.y);
    if (x != v->tree->node.x || y != v->tree->node.y)
      TRACE("place %s: content %d,%d geometry %d,%d %dx%d\n", f->app_id, v->content.x, v->content.y, g.x, g.y, g.width, g.height);
    wlr_scene_node_set_position(&v->tree->node, x, y);
    return;
  }
  wlr_scene_node_set_position(&v->tree->node, f->lx, 0);
}

static void frame_attach(struct frame *f, struct view *v) {
  if (f->orphan_timer) {
    wl_event_source_remove(f->orphan_timer);
    f->orphan_timer = NULL;
  }
  f->view = v;
  v->frame = f;
  snprintf(f->app_id, sizeof f->app_id, "%s", app_id_of(v));
  frame_place_view(f);
  apply_x11_props(f);
}

static struct frame *frame_create(struct view *v, int w, int h) {
  struct server *s = v->s;
  struct frame *f = calloc(1, sizeof *f);
  s->creating = f; // its pointer is announced from inside the call
  struct wlr_output *o = wlr_x11_output_create(s->x11);
  s->creating = NULL;
  if (!o) {
    pointer_detach(f);
    free(f);
    return NULL;
  }
  wlr_output_init_render(o, s->allocator, s->renderer);
  struct wlr_output_state st;
  wlr_output_state_init(&st);
  wlr_output_state_set_enabled(&st, true);
  wlr_output_state_set_custom_mode(&st, w, h, 0);
  wlr_output_commit_state(o, &st);
  wlr_output_state_finish(&st);

  f->output = o;
  f->slot = s->next_slot++;
  f->lx = 100000 + f->slot * 10000; // each window its own spot in the layout
  struct wlr_output_layout_output *lo = wlr_output_layout_add(s->layout, o, f->lx, 0);
  f->scene_output = wlr_scene_output_create(s->scene, o);
  wlr_scene_output_layout_add_output(s->scene_layout, lo, f->scene_output);
  wl_list_insert(&s->frames, &f->link);

  f->out_frame.notify = on_out_frame;
  wl_signal_add(&o->events.frame, &f->out_frame);
  f->out_request_state.notify = on_out_request_state;
  wl_signal_add(&o->events.request_state, &f->out_request_state);
  f->out_destroy.notify = on_out_destroy;
  wl_signal_add(&o->events.destroy, &f->out_destroy);

  // The X window id isn't exposed by wlroots: tag the window with a unique
  // title and look it up, then set the real title and WM_CLASS on it.
  snprintf(f->nonce, sizeof f->nonce, "nene-droidwm-%d-%d", getpid(), f->slot);
  wlr_x11_output_set_title(o, f->nonce);
  f->find_timer = wl_event_loop_add_timer(s->loop, find_timer_cb, f);
  wl_event_source_timer_update(f->find_timer, 5);
  frame_attach(f, v);
  TRACE("frame %p created for %s, %dx%d\n", (void *)f, f->app_id, w, h);
  return f;
}

// The toplevel went away: Android apps get a moment to bring a new one.
static void view_release_frame(struct view *v) {
  struct frame *f = v->frame;
  if (!f) return;
  v->frame = NULL;
  f->view = NULL;
  if (strncmp(f->app_id, "waydroid.", 9) == 0) {
    f->orphan_timer = wl_event_loop_add_timer(S.loop, orphan_timer_cb, f);
    wl_event_source_timer_update(f->orphan_timer, 2500);
  } else {
    frame_destroy(f);
  }
}

// ------------------------------------------------------------------ toplevels

// Real windows only: Waydroid also maps a 1x1 helper toplevel.
#define MIN_FRAME 48

struct content_ctx {
  struct wlr_surface *root;
  int dw, dh;            // Android's display
  struct wlr_box box, all;
  int n, n_all;
  char trace[512];
  int tlen;
};

static void box_union(struct wlr_box *b, int *n, int x, int y, int w, int h) {
  if ((*n)++ == 0) {
    *b = (struct wlr_box){x, y, w, h};
    return;
  }
  int x2 = b->x + b->width > x + w ? b->x + b->width : x + w;
  int y2 = b->y + b->height > y + h ? b->y + b->height : y + h;
  if (x < b->x) b->x = x;
  if (y < b->y) b->y = y;
  b->width = x2 - b->x;
  b->height = y2 - b->y;
}

static void content_add(struct wlr_surface *surface, int sx, int sy, void *data) {
  struct content_ctx *c = data;
  // the root surface is Waydroid's transparent full-display backdrop
  if (surface == c->root || !wlr_surface_has_buffer(surface)) return;
  int w = surface->current.width, h = surface->current.height;
  if (w <= 0 || h <= 0) return;
  if (c->tlen < (int)sizeof c->trace - 32)
    c->tlen += snprintf(c->trace + c->tlen, sizeof c->trace - c->tlen, " [%d,%d %dx%d]", sx, sy, w, h);
  box_union(&c->all, &c->n_all, sx, sy, w, h);
  // display-sized layers (backdrops, dimming) aren't the app, nor is a
  // cursor-sized one (a cursor drawn on a subsurface)
  if (w >= c->dw - 2 && h >= c->dh - 2) return;
  if (w <= 64 && h <= 64) return;
  box_union(&c->box, &c->n, sx, sy, w, h);
}

// Waydroid's windows span the whole Android display; the app is drawn in
// subsurfaces at its task bounds. Their union is what the X window shows.
static bool android_content(struct view *v, struct wlr_box *out) {
  struct wlr_box g = v->toplevel->base->geometry;
  struct content_ctx c = {.root = v->toplevel->base->surface, .dw = g.width, .dh = g.height};
  wlr_surface_for_each_surface(c.root, content_add, &c);
  if (c.n_all == 0) return false;
  struct wlr_box b = c.n ? c.box : c.all; // an app filling the display
  if (b.x != v->content.x || b.y != v->content.y || b.width != v->content.width || b.height != v->content.height)
    TRACE("%s layers:%s -> %d,%d %dx%d\n", app_id_of(v), c.trace, b.x, b.y, b.width, b.height);
  *out = b;
  return true;
}

// Android maximized the app (it fills Android's display): tell the WM, which
// maximizes the frame; Android's display is sized to fit it exactly.
static void frame_sync_maximized(struct frame *f) {
  struct view *v = f->view;
  if (!v || !v->android || !f->xwin) return;
  struct wlr_box g = v->toplevel->base->geometry;
  bool want = v->content.width >= g.width && v->content.height >= g.height;
  if (want == f->maximized) return;
  f->maximized = want;
  TRACE("frame %p %smaximized by Android\n", (void *)f, want ? "" : "un");
  send_root_message(f->xwin, S.a_net_wm_state, want ? 1 : 0, S.a_max_v, S.a_max_h);
}

static void view_update(struct view *v) {
  if (!v->mapped) return;
  if (hidden) {
    wlr_scene_node_set_position(&v->tree->node, 0, 0); // on the headless output
    return;
  }
  // multi-window mode: "Waydroid" is a helper (calibration, background);
  // apps, launcher included, come as their own tasks
  if (multiwin && strcmp(app_id_of(v), "Waydroid") == 0) return;
  struct wlr_box g; // what the X window follows
  if (v->android) {
    if (!android_content(v, &g)) return; // nothing drawn (yet): no window
    v->content = g;
  } else {
    g = v->toplevel->base->geometry;
    if (g.width <= 0 || g.height <= 0) {
      g.width = v->toplevel->base->surface->current.width;
      g.height = v->toplevel->base->surface->current.height;
    }
  }
  if (!v->frame) {
    if (g.width < MIN_FRAME || g.height < MIN_FRAME) return;
    struct frame *orphan = NULL, *f;
    wl_list_for_each(f, &S.frames, link) {
      if (!f->view && strcmp(f->app_id, app_id_of(v)) == 0) orphan = f;
    }
    if (orphan) {
      TRACE("frame %p re-adopted by %s\n", (void *)orphan, app_id_of(v));
      frame_attach(orphan, v);
      frame_set_size(orphan, g.width, g.height);
    } else if (!frame_create(v, g.width, g.height)) {
      return;
    }
    v->last_geom = g;
    frame_sync_maximized(v->frame);
    focus_view(v);
    return;
  }
  // follow the client's own size changes (not our echo of the WM's)
  if (g.width != v->last_geom.width || g.height != v->last_geom.height) {
    TRACE("frame %p follows client size %dx%d\n", (void *)v->frame, g.width, g.height);
    v->frame->snaps = 0;
    frame_set_size(v->frame, g.width, g.height);
  }
  if (v->android) frame_place_view(v->frame); // geometry and content both move
  v->last_geom = g;
  frame_sync_maximized(v->frame);
}

static void on_map(struct wl_listener *l, void *data) {
  (void)data;
  struct view *v = wl_container_of(l, v, map);
  TRACE("map %p app=%s title=%s %dx%d\n", (void *)v, v->toplevel->app_id, v->toplevel->title,
        v->toplevel->base->geometry.width, v->toplevel->base->geometry.height);
  v->mapped = true;
  // Waydroid's single window is an ordinary toplevel: its configure resizes
  // Android's display, which is exactly what resizing the window should do.
  // In single-window mode Waydroid names its one window after the app on
  // screen ("waydroid.<package>"), so only NENE_DROIDWM_MULTIWINDOW=1 means
  // per-task toplevels.
  v->android = multiwin && strncmp(app_id_of(v), "waydroid.", 9) == 0;
  wlr_scene_node_set_enabled(&v->tree->node, true);
  view_update(v);
}

static void on_unmap(struct wl_listener *l, void *data) {
  (void)data;
  struct view *v = wl_container_of(l, v, unmap);
  TRACE("unmap %p\n", (void *)v);
  v->mapped = false;
  wlr_scene_node_set_enabled(&v->tree->node, false);
  if (S.focused == v) {
    S.focused = NULL;
    wlr_seat_keyboard_clear_focus(S.seat);
  }
  view_release_frame(v);
}

static void on_commit(struct wl_listener *l, void *data) {
  (void)data;
  struct view *v = wl_container_of(l, v, commit);
  if (v->toplevel->base->initial_commit) {
    wlr_xdg_toplevel_set_size(v->toplevel, 0, 0); // the client picks its size
    return;
  }
  view_update(v);
  if (v->frame) wlr_output_schedule_frame(v->frame->output);
}

static void on_title(struct wl_listener *l, void *data) {
  (void)data;
  struct view *v = wl_container_of(l, v, set_title);
  if (v->frame) apply_x11_props(v->frame);
}

static void on_app_id(struct wl_listener *l, void *data) {
  (void)data;
  struct view *v = wl_container_of(l, v, set_app_id);
  if (v->frame) {
    snprintf(v->frame->app_id, sizeof v->frame->app_id, "%s", app_id_of(v));
    apply_x11_props(v->frame);
  }
}

// Android's own caption buttons: minimize / maximize go to the NeneOS WM.
static void on_req_min(struct wl_listener *l, void *data) {
  (void)data;
  struct view *v = wl_container_of(l, v, req_min);
  if (v->frame && v->frame->xwin) send_root_message(v->frame->xwin, S.a_change_state, 3 /* IconicState */, 0, 0);
  if (v->toplevel->base->initialized) wlr_xdg_surface_schedule_configure(v->toplevel->base);
}

static void on_req_max(struct wl_listener *l, void *data) {
  (void)data;
  struct view *v = wl_container_of(l, v, req_max);
  // Waydroid asks for maximized while it measures the screen; its real
  // maximize shows as the app filling the display (frame_sync_maximized)
  if (v->android) {
    if (v->toplevel->base->initialized) wlr_xdg_surface_schedule_configure(v->toplevel->base);
    return;
  }
  if (v->frame && v->frame->xwin)
    send_root_message(v->frame->xwin, S.a_net_wm_state, v->toplevel->requested.maximized ? 1 : 0, S.a_max_v, S.a_max_h);
  if (v->toplevel->base->initialized) wlr_xdg_surface_schedule_configure(v->toplevel->base);
}

struct popup {
  struct wlr_xdg_popup *popup;
  struct wl_listener commit, destroy;
};

static void on_popup_destroy(struct wl_listener *l, void *data) {
  (void)data;
  struct popup *p = wl_container_of(l, p, destroy);
  wl_list_remove(&p->commit.link);
  wl_list_remove(&p->destroy.link);
  free(p);
}

static void on_popup_commit(struct wl_listener *l, void *data) {
  (void)data;
  struct popup *p = wl_container_of(l, p, commit);
  if (p->popup->base->initial_commit) wlr_xdg_surface_schedule_configure(p->popup->base);
}

// Popups (menus) live in their parent's scene tree, so they show in the
// parent's X window.
static void on_new_popup(struct wl_listener *l, void *data) {
  (void)l;
  struct wlr_xdg_popup *xp = data;
  struct wlr_xdg_surface *parent = xp->parent ? wlr_xdg_surface_try_from_wlr_surface(xp->parent) : NULL;
  if (!parent || !parent->data) return;
  struct wlr_scene_tree *ptree = parent->data;
  xp->base->data = wlr_scene_xdg_surface_create(ptree, xp->base);
  struct popup *p = calloc(1, sizeof *p);
  p->popup = xp;
  p->commit.notify = on_popup_commit;
  wl_signal_add(&xp->base->surface->events.commit, &p->commit);
  p->destroy.notify = on_popup_destroy;
  wl_signal_add(&xp->events.destroy, &p->destroy);
}

static void on_destroy(struct wl_listener *l, void *data) {
  (void)data;
  struct view *v = wl_container_of(l, v, destroy);
  TRACE("destroy %p\n", (void *)v);
  view_release_frame(v);
  if (S.focused == v) S.focused = NULL;
  wl_list_remove(&v->commit.link);
  wl_list_remove(&v->map.link);
  wl_list_remove(&v->unmap.link);
  wl_list_remove(&v->destroy.link);
  wl_list_remove(&v->set_title.link);
  wl_list_remove(&v->set_app_id.link);
  wl_list_remove(&v->req_min.link);
  wl_list_remove(&v->req_max.link);
  wl_list_remove(&v->link);
  free(v);
}

static void on_new_toplevel(struct wl_listener *l, void *data) {
  struct server *s = wl_container_of(l, s, new_toplevel);
  struct wlr_xdg_toplevel *t = data;
  struct view *v = calloc(1, sizeof *v);
  TRACE("new toplevel %p\n", (void *)v);
  v->s = s;
  v->toplevel = t;
  v->tree = wlr_scene_xdg_surface_create(&s->scene->tree, t->base);
  wlr_scene_node_set_enabled(&v->tree->node, false);
  t->base->data = v->tree;
  wl_list_insert(&s->views, &v->link);

  v->commit.notify = on_commit;
  wl_signal_add(&t->base->surface->events.commit, &v->commit);
  v->map.notify = on_map;
  wl_signal_add(&t->base->surface->events.map, &v->map);
  v->unmap.notify = on_unmap;
  wl_signal_add(&t->base->surface->events.unmap, &v->unmap);
  v->destroy.notify = on_destroy;
  wl_signal_add(&t->events.destroy, &v->destroy);
  v->set_title.notify = on_title;
  wl_signal_add(&t->events.set_title, &v->set_title);
  v->set_app_id.notify = on_app_id;
  wl_signal_add(&t->events.set_app_id, &v->set_app_id);
  v->req_min.notify = on_req_min;
  wl_signal_add(&t->events.request_minimize, &v->req_min);
  v->req_max.notify = on_req_max;
  wl_signal_add(&t->events.request_maximize, &v->req_max);
}

// ------------------------------------------------------------------ input

static void on_key(struct wl_listener *l, void *data) {
  struct keyboard *k = wl_container_of(l, k, key);
  struct wlr_keyboard_key_event *e = data;
  wlr_seat_set_keyboard(S.seat, k->kb);
  wlr_seat_keyboard_notify_key(S.seat, e->time_msec, e->keycode, e->state);
}

static void on_modifiers(struct wl_listener *l, void *data) {
  (void)data;
  struct keyboard *k = wl_container_of(l, k, modifiers);
  wlr_seat_set_keyboard(S.seat, k->kb);
  wlr_seat_keyboard_notify_modifiers(S.seat, &k->kb->modifiers);
}

static void on_kb_destroy(struct wl_listener *l, void *data) {
  (void)data;
  struct keyboard *k = wl_container_of(l, k, destroy);
  wl_list_remove(&k->key.link);
  wl_list_remove(&k->modifiers.link);
  wl_list_remove(&k->destroy.link);
  wl_list_remove(&k->link);
  free(k);
}

static void on_new_input(struct wl_listener *l, void *data) {
  struct server *s = wl_container_of(l, s, new_input);
  struct wlr_input_device *dev = data;
  if (dev->type == WLR_INPUT_DEVICE_KEYBOARD) {
    struct keyboard *k = calloc(1, sizeof *k);
    k->s = s;
    k->kb = wlr_keyboard_from_input_device(dev);
    struct xkb_context *ctx = xkb_context_new(XKB_CONTEXT_NO_FLAGS);
    struct xkb_keymap *km = xkb_keymap_new_from_names(ctx, NULL, XKB_KEYMAP_COMPILE_NO_FLAGS);
    wlr_keyboard_set_keymap(k->kb, km);
    xkb_keymap_unref(km);
    xkb_context_unref(ctx);
    wlr_keyboard_set_repeat_info(k->kb, 25, 600);
    k->key.notify = on_key;
    wl_signal_add(&k->kb->events.key, &k->key);
    k->modifiers.notify = on_modifiers;
    wl_signal_add(&k->kb->events.modifiers, &k->modifiers);
    k->destroy.notify = on_kb_destroy;
    wl_signal_add(&dev->events.destroy, &k->destroy);
    wl_list_insert(&s->keyboards, &k->link);
    wlr_seat_set_keyboard(s->seat, k->kb);
  } else if (dev->type == WLR_INPUT_DEVICE_POINTER) {
    if (s->creating) pointer_attach(s->creating, wlr_pointer_from_input_device(dev));
  }
  wlr_seat_set_capabilities(s->seat, WL_SEAT_CAPABILITY_POINTER | WL_SEAT_CAPABILITY_KEYBOARD);
}

// ------------------------------------------------------------------ main

static void on_crash(int sig) {
  void *bt[64];
  int n = backtrace(bt, 64);
  fprintf(stderr, "nene-droidwm: fatal signal %d\n", sig);
  backtrace_symbols_fd(bt, n, 2);
  signal(sig, SIG_DFL);
  raise(sig);
}


static struct wlr_scene_output *headless_scene;

static void on_headless_frame(struct wl_listener *l, void *data) {
  (void)l, (void)data;
  wlr_scene_output_commit(headless_scene, NULL);
  struct timespec now;
  clock_gettime(CLOCK_MONOTONIC, &now);
  wlr_scene_output_send_frame_done(headless_scene, &now);
}

int main(int argc, char **argv) {
  const char *startup = NULL;
  int c;
  while ((c = getopt(argc, argv, "s:Hh")) != -1) {
    if (c == 's') startup = optarg;
    else if (c == 'H') hidden = true;
    else {
      fprintf(stderr, "usage: %s [-H] [-s startup-command]\n", argv[0]);
      return c == 'h' ? 0 : 1;
    }
  }
  wlr_log_init(getenv("NENE_DROIDWM_DEBUG") ? WLR_DEBUG : WLR_ERROR, NULL);
  multiwin = getenv("NENE_DROIDWM_MULTIWINDOW") != NULL;
  resize_cmd = getenv("NENE_DROIDWM_RESIZE");
  signal(SIGCHLD, SIG_IGN); // reap children automatically
  signal(SIGSEGV, on_crash);
  signal(SIGABRT, on_crash);
  setvbuf(stderr, NULL, _IONBF, 0);

  S.xc = xcb_connect(NULL, NULL);
  if (xcb_connection_has_error(S.xc)) {
    fprintf(stderr, "nene-droidwm: cannot open X display\n");
    return 1;
  }
  xcb_screen_t *scr = xcb_setup_roots_iterator(xcb_get_setup(S.xc)).data;
  S.xroot = scr->root;
  S.screen_w = scr->width_in_pixels;
  S.screen_h = scr->height_in_pixels;
  S.a_net_wm_name = atom("_NET_WM_NAME");
  S.a_utf8 = atom("UTF8_STRING");
  S.a_wm_class = XCB_ATOM_WM_CLASS;
  S.a_change_state = atom("WM_CHANGE_STATE");
  S.a_net_wm_state = atom("_NET_WM_STATE");
  S.a_max_v = atom("_NET_WM_STATE_MAXIMIZED_VERT");
  S.a_max_h = atom("_NET_WM_STATE_MAXIMIZED_HORZ");

  S.display = wl_display_create();
  S.loop = wl_display_get_event_loop(S.display);
  wl_list_init(&S.views);
  wl_list_init(&S.frames);
  wl_list_init(&S.keyboards);

  S.backend = wlr_multi_backend_create(S.loop);
  S.x11 = wlr_x11_backend_create(S.loop, NULL);
  S.headless = wlr_headless_backend_create(S.loop);
  if (!S.x11 || !S.headless) {
    fprintf(stderr, "nene-droidwm: cannot create backends\n");
    return 1;
  }
  wlr_multi_backend_add(S.backend, S.x11);
  wlr_multi_backend_add(S.backend, S.headless);

  S.renderer = wlr_renderer_autocreate(S.backend);
  if (!S.renderer) {
    fprintf(stderr, "nene-droidwm: no renderer\n");
    return 1;
  }
  wlr_renderer_init_wl_display(S.renderer, S.display);
  S.allocator = wlr_allocator_autocreate(S.backend, S.renderer);
  if (!S.allocator) {
    fprintf(stderr, "nene-droidwm: no allocator\n");
    return 1;
  }

  wlr_compositor_create(S.display, 5, S.renderer);
  wlr_subcompositor_create(S.display);
  wlr_data_device_manager_create(S.display);
  wlr_viewporter_create(S.display);
  wlr_single_pixel_buffer_manager_v1_create(S.display);
  wlr_presentation_create(S.display, S.backend, 2);
  if (wlr_renderer_get_texture_formats(S.renderer, WLR_BUFFER_CAP_DMABUF))
    wlr_linux_dmabuf_v1_create_with_renderer(S.display, 4, S.renderer);

  S.layout = wlr_output_layout_create(S.display);
  S.scene = wlr_scene_create();
  S.scene_layout = wlr_scene_attach_output_layout(S.scene, S.layout);

  S.xdg = wlr_xdg_shell_create(S.display, 3);
  S.new_toplevel.notify = on_new_toplevel;
  wl_signal_add(&S.xdg->events.new_toplevel, &S.new_toplevel);
  static struct wl_listener popup_l = {.notify = on_new_popup};
  wl_signal_add(&S.xdg->events.new_popup, &popup_l);

  S.seat = wlr_seat_create(S.display, "seat0");
  S.new_input.notify = on_new_input;
  wl_signal_add(&S.backend->events.new_input, &S.new_input);

  const char *sock = wl_display_add_socket_auto(S.display);
  if (!sock) {
    fprintf(stderr, "nene-droidwm: cannot create a Wayland socket (XDG_RUNTIME_DIR?)\n");
    return 1;
  }
  if (!wlr_backend_start(S.backend)) {
    fprintf(stderr, "nene-droidwm: cannot start backend\n");
    return 1;
  }

  // the screen-sized virtual output clients measure themselves against
  // Android's display size (NeneOS passes a maximized window's client area)
  int dw = S.screen_w, dh = S.screen_h;
  const char *ds = getenv("NENE_DROIDWM_DISPLAY");
  if (ds && sscanf(ds, "%dx%d", &dw, &dh) != 2) dw = S.screen_w, dh = S.screen_h;
  if (dw < 320 || dh < 240) dw = S.screen_w, dh = S.screen_h;
  struct wlr_output *ho = wlr_headless_add_output(S.headless, dw, dh);
  wlr_output_init_render(ho, S.allocator, S.renderer);
  struct wlr_output_state st;
  wlr_output_state_init(&st);
  wlr_output_state_set_enabled(&st, true);
  wlr_output_state_set_custom_mode(&st, dw, dh, 60000);
  wlr_output_commit_state(ho, &st);
  wlr_output_state_finish(&st);
  struct wlr_output_layout_output *hlo = wlr_output_layout_add(S.layout, ho, 0, 0);
  if (hidden) {
    // render the main display off-screen so its clients keep getting frame
    // callbacks (Android paces SurfaceFlinger on them)
    static struct wlr_scene_output *hso;
    static struct wl_listener hframe;
    hso = wlr_scene_output_create(S.scene, ho);
    wlr_scene_output_layout_add_output(S.scene_layout, hlo, hso);
    hframe.notify = on_headless_frame;
    wl_signal_add(&ho->events.frame, &hframe);
    headless_scene = hso;
  }

  setenv("WAYLAND_DISPLAY", sock, 1);
  printf("WAYLAND_DISPLAY=%s\n", sock);
  fflush(stdout);
  if (startup && fork() == 0) {
    signal(SIGCHLD, SIG_DFL);
    execl("/bin/sh", "/bin/sh", "-c", startup, (char *)NULL);
    _exit(127);
  }

  wl_display_run(S.display);
  wl_display_destroy_clients(S.display);
  wl_display_destroy(S.display);
  xcb_disconnect(S.xc);
  return 0;
}
