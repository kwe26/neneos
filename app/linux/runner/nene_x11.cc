// NeneLinuxSystem - X11 window manager half of the NeneOS "X11 pathway".
//
// Uses its own Xlib connection (GDK keeps its own), selects
// SubstructureRedirect on the root window and reports client windows to Dart.
// Dart decides where each client goes (the client area of a NeneOS window
// frame) and whether it is visible; we never reparent, we just move/resize the
// real X window on top of the Flutter surface. Hidden windows are parked
// off-screen instead of unmapped so clients never notice.

#include "nene_x11.h"

#include <X11/Xatom.h>
#include <X11/Xlib.h>
#include <X11/Xutil.h>
#include <X11/extensions/Xcomposite.h>
#include <gdk/gdkx.h>
#include <glib-unix.h>
#include <unistd.h>

#include <algorithm>
#include <cstring>
#include <map>
#include <string>
#include <vector>

namespace {

constexpr int kOffscreen = -32000;

struct Client {
  Window win = 0;
  bool mapped = false;   // mapped by us after the first placement
  bool visible = true;   // false = parked off-screen
  int x = 0, y = 0, w = 1, h = 1;
};

Display* dpy = nullptr;
// Composite: each client keeps its own off-screen pixels, so snapshots are
// right even while another window covers it.
bool have_composite = false;
Window root = 0;
Window check_win = 0;
Window shell_xid = 0;
GtkWindow* shell_window = nullptr;
FlMethodChannel* channel = nullptr;
guint fd_watch = 0;
std::map<Window, Client> clients;
XErrorHandler prev_handler = nullptr;
bool handler_installed = false;
int last_error = 0;
Window focused = 0;

Atom A_NET_MAX_V, A_NET_MAX_H;
Atom A_WM_PROTOCOLS, A_WM_DELETE, A_WM_STATE, A_WM_CHANGE_STATE, A_UTF8, A_NET_WM_NAME,
    A_NET_WM_ICON, A_NET_WM_PID, A_NET_SUPPORTED, A_NET_CHECK, A_NET_ACTIVE, A_NET_CLIENT_LIST,
    A_NET_CLOSE, A_NET_WM_TYPE, A_NET_WM_STATE, T_DOCK, T_DESKTOP, T_SPLASH, T_NOTIFICATION,
    T_TOOLTIP, T_MENU, T_POPUP, T_DROPDOWN, T_COMBO, T_DND, T_DIALOG;

int on_x_error(Display* d, XErrorEvent* e) {
  if (d == dpy) {
    last_error = e->error_code;
    return 0;  // clients come and go; errors on our connection are expected
  }
  return prev_handler ? prev_handler(d, e) : 0;
}

void intern_atoms() {
  auto a = [](const char* n) { return XInternAtom(dpy, n, False); };
  A_WM_PROTOCOLS = a("WM_PROTOCOLS");
  A_WM_DELETE = a("WM_DELETE_WINDOW");
  A_WM_STATE = a("WM_STATE");
  A_WM_CHANGE_STATE = a("WM_CHANGE_STATE");
  A_NET_MAX_V = a("_NET_WM_STATE_MAXIMIZED_VERT");
  A_NET_MAX_H = a("_NET_WM_STATE_MAXIMIZED_HORZ");
  A_UTF8 = a("UTF8_STRING");
  A_NET_WM_NAME = a("_NET_WM_NAME");
  A_NET_WM_ICON = a("_NET_WM_ICON");
  A_NET_WM_PID = a("_NET_WM_PID");
  A_NET_SUPPORTED = a("_NET_SUPPORTED");
  A_NET_CHECK = a("_NET_SUPPORTING_WM_CHECK");
  A_NET_ACTIVE = a("_NET_ACTIVE_WINDOW");
  A_NET_CLIENT_LIST = a("_NET_CLIENT_LIST");
  A_NET_CLOSE = a("_NET_CLOSE_WINDOW");
  A_NET_WM_TYPE = a("_NET_WM_WINDOW_TYPE");
  A_NET_WM_STATE = a("_NET_WM_STATE");
  T_DOCK = a("_NET_WM_WINDOW_TYPE_DOCK");
  T_DESKTOP = a("_NET_WM_WINDOW_TYPE_DESKTOP");
  T_SPLASH = a("_NET_WM_WINDOW_TYPE_SPLASH");
  T_NOTIFICATION = a("_NET_WM_WINDOW_TYPE_NOTIFICATION");
  T_TOOLTIP = a("_NET_WM_WINDOW_TYPE_TOOLTIP");
  T_MENU = a("_NET_WM_WINDOW_TYPE_MENU");
  T_POPUP = a("_NET_WM_WINDOW_TYPE_POPUP_MENU");
  T_DROPDOWN = a("_NET_WM_WINDOW_TYPE_DROPDOWN_MENU");
  T_COMBO = a("_NET_WM_WINDOW_TYPE_COMBO");
  T_DND = a("_NET_WM_WINDOW_TYPE_DND");
  T_DIALOG = a("_NET_WM_WINDOW_TYPE_DIALOG");
}

// ------------------------------------------------------------------ properties

std::string get_title(Window w) {
  std::string s;
  Atom type;
  int fmt;
  unsigned long n, after;
  unsigned char* data = nullptr;
  if (XGetWindowProperty(dpy, w, A_NET_WM_NAME, 0, 1024, False, A_UTF8, &type, &fmt, &n, &after,
                         &data) == Success &&
      data) {
    if (n > 0) s.assign(reinterpret_cast<char*>(data), n);
    XFree(data);
  }
  if (s.empty()) {
    char* name = nullptr;
    if (XFetchName(dpy, w, &name) && name) {
      s = name;
      XFree(name);
    }
  }
  return s;
}

long get_cardinal(Window w, Atom prop) {
  Atom type;
  int fmt;
  unsigned long n, after;
  unsigned char* data = nullptr;
  long v = 0;
  if (XGetWindowProperty(dpy, w, prop, 0, 1, False, XA_CARDINAL, &type, &fmt, &n, &after, &data) ==
          Success &&
      data) {
    if (n > 0) v = reinterpret_cast<long*>(data)[0];
    XFree(data);
  }
  return v;
}

std::vector<Atom> get_atoms(Window w, Atom prop) {
  std::vector<Atom> out;
  Atom type;
  int fmt;
  unsigned long n, after;
  unsigned char* data = nullptr;
  if (XGetWindowProperty(dpy, w, prop, 0, 64, False, XA_ATOM, &type, &fmt, &n, &after, &data) ==
          Success &&
      data) {
    Atom* a = reinterpret_cast<Atom*>(data);
    out.assign(a, a + n);
    XFree(data);
  }
  return out;
}

// _NET_WM_ICON -> premultiplied RGBA, the size closest to 64px.
FlValue* get_icon(Window w) {
  Atom type;
  int fmt;
  unsigned long n, after;
  unsigned char* data = nullptr;
  if (XGetWindowProperty(dpy, w, A_NET_WM_ICON, 0, 1 << 22, False, XA_CARDINAL, &type, &fmt, &n,
                         &after, &data) != Success ||
      !data)
    return nullptr;
  // Xlib hands format-32 data back as an array of C longs.
  unsigned long* p = reinterpret_cast<unsigned long*>(data);
  unsigned long best = 0, best_w = 0, best_h = 0;
  long best_score = -1;
  for (unsigned long i = 0; i + 2 <= n;) {
    unsigned long iw = p[i], ih = p[i + 1];
    if (iw == 0 || ih == 0 || iw > 1024 || ih > 1024 || i + 2 + iw * ih > n) break;
    long score = 100000 - std::abs(static_cast<long>(iw) - 64) * 10 + (iw >= 48 ? 500 : 0);
    if (score > best_score) {
      best_score = score;
      best = i + 2;
      best_w = iw;
      best_h = ih;
    }
    i += 2 + iw * ih;
  }
  FlValue* result = nullptr;
  if (best_w > 0) {
    std::vector<uint8_t> rgba(best_w * best_h * 4);
    for (unsigned long k = 0; k < best_w * best_h; k++) {
      uint32_t v = static_cast<uint32_t>(p[best + k]);
      uint32_t a = v >> 24, r = (v >> 16) & 0xff, g = (v >> 8) & 0xff, b = v & 0xff;
      rgba[k * 4 + 0] = r * a / 255;
      rgba[k * 4 + 1] = g * a / 255;
      rgba[k * 4 + 2] = b * a / 255;
      rgba[k * 4 + 3] = a;
    }
    result = fl_value_new_map();
    fl_value_set_string_take(result, "w", fl_value_new_int(best_w));
    fl_value_set_string_take(result, "h", fl_value_new_int(best_h));
    fl_value_set_string_take(result, "pixels", fl_value_new_uint8_list(rgba.data(), rgba.size()));
  }
  XFree(data);
  return result;
}

// ------------------------------------------------------------------ dart events

void emit(const char* type, Window w, FlValue* map) {
  if (map == nullptr) map = fl_value_new_map();
  fl_value_set_string_take(map, "type", fl_value_new_string(type));
  fl_value_set_string_take(map, "id", fl_value_new_int(static_cast<int64_t>(w)));
  if (channel) fl_method_channel_invoke_method(channel, "event", map, nullptr, nullptr, nullptr);
  fl_value_unref(map);
}

void update_client_list() {
  std::vector<Window> ids;
  for (auto& kv : clients) ids.push_back(kv.first);
  XChangeProperty(dpy, root, A_NET_CLIENT_LIST, XA_WINDOW, 32, PropModeReplace,
                  reinterpret_cast<unsigned char*>(ids.data()), ids.size());
}

void set_wm_state(Window w, long state) {
  long data[2] = {state, None};
  XChangeProperty(dpy, w, A_WM_STATE, A_WM_STATE, 32, PropModeReplace,
                  reinterpret_cast<unsigned char*>(data), 2);
}

void focus_client(Window w) {
  XRaiseWindow(dpy, w);
  XSetInputFocus(dpy, w, RevertToPointerRoot, CurrentTime);
  XChangeProperty(dpy, root, A_NET_ACTIVE, XA_WINDOW, 32, PropModeReplace,
                  reinterpret_cast<unsigned char*>(&w), 1);
  focused = w;
}

void focus_shell() {
  if (shell_xid) XSetInputFocus(dpy, shell_xid, RevertToPointerRoot, CurrentTime);
  focused = 0;
}

bool is_own(Window w) {
  if (w == shell_xid || w == check_win) return true;
  return get_cardinal(w, A_NET_WM_PID) == getpid();
}

bool should_manage(Window w, const XWindowAttributes& a) {
  if (a.override_redirect || a.c_class == InputOnly) return false;
  if (is_own(w)) return false;
  for (Atom t : get_atoms(w, A_NET_WM_TYPE)) {
    if (t == T_DOCK || t == T_DESKTOP || t == T_SPLASH || t == T_NOTIFICATION || t == T_TOOLTIP ||
        t == T_MENU || t == T_POPUP || t == T_DROPDOWN || t == T_COMBO || t == T_DND)
      return false;
  }
  return true;
}

void manage(Window w, const XWindowAttributes& a, bool already_mapped) {
  Client c;
  c.win = w;
  c.x = a.x;
  c.y = a.y;
  c.w = std::max(1, a.width);
  c.h = std::max(1, a.height);
  c.mapped = already_mapped;
  clients[w] = c;

  XSelectInput(dpy, w, PropertyChangeMask | StructureNotifyMask);
  XGrabButton(dpy, AnyButton, AnyModifier, w, False, ButtonPressMask, GrabModeSync, GrabModeAsync,
              None, None);
  XSetWindowBorderWidth(dpy, w, 0);
  if (have_composite) XCompositeRedirectWindow(dpy, w, CompositeRedirectAutomatic);

  FlValue* m = fl_value_new_map();
  fl_value_set_string_take(m, "title", fl_value_new_string(get_title(w).c_str()));
  XClassHint hint;
  if (XGetClassHint(dpy, w, &hint)) {
    if (hint.res_class) {
      fl_value_set_string_take(m, "wmClass", fl_value_new_string(hint.res_class));
      XFree(hint.res_class);
    }
    if (hint.res_name) {
      fl_value_set_string_take(m, "wmInstance", fl_value_new_string(hint.res_name));
      XFree(hint.res_name);
    }
  }
  XSizeHints sh;
  long supplied = 0;
  int min_w = 0, min_h = 0;
  if (XGetWMNormalHints(dpy, w, &sh, &supplied) && (sh.flags & PMinSize)) {
    min_w = sh.min_width;
    min_h = sh.min_height;
  }
  Window transient = 0;
  XGetTransientForHint(dpy, w, &transient);
  bool dialog = transient != 0;
  for (Atom t : get_atoms(w, A_NET_WM_TYPE))
    if (t == T_DIALOG) dialog = true;
  fl_value_set_string_take(m, "pid", fl_value_new_int(get_cardinal(w, A_NET_WM_PID)));
  fl_value_set_string_take(m, "w", fl_value_new_int(c.w));
  fl_value_set_string_take(m, "h", fl_value_new_int(c.h));
  fl_value_set_string_take(m, "minW", fl_value_new_int(min_w));
  fl_value_set_string_take(m, "minH", fl_value_new_int(min_h));
  fl_value_set_string_take(m, "dialog", fl_value_new_bool(dialog));
  fl_value_set_string_take(m, "transientFor", fl_value_new_int(static_cast<int64_t>(transient)));
  FlValue* icon = get_icon(w);
  if (icon) fl_value_set_string_take(m, "icon", icon);
  emit("mapped", w, m);
  update_client_list();
}

void unmanage(Window w, bool destroyed) {
  auto it = clients.find(w);
  if (it == clients.end()) return;
  clients.erase(it);
  if (!destroyed) {
    if (have_composite) XCompositeUnredirectWindow(dpy, w, CompositeRedirectAutomatic);
    XUngrabButton(dpy, AnyButton, AnyModifier, w);
    XSelectInput(dpy, w, 0);
    set_wm_state(w, WithdrawnState);
  }
  if (focused == w) focus_shell();
  emit("unmapped", w, nullptr);
  update_client_list();
}

void send_configure_notify(const Client& c) {
  XConfigureEvent ce;
  memset(&ce, 0, sizeof(ce));
  ce.type = ConfigureNotify;
  ce.display = dpy;
  ce.event = c.win;
  ce.window = c.win;
  ce.x = c.visible ? c.x : kOffscreen;
  ce.y = c.visible ? c.y : kOffscreen;
  ce.width = c.w;
  ce.height = c.h;
  ce.border_width = 0;
  ce.above = None;
  ce.override_redirect = False;
  XSendEvent(dpy, c.win, False, StructureNotifyMask, reinterpret_cast<XEvent*>(&ce));
}

// ------------------------------------------------------------------ X events

void handle(XEvent& ev) {
  switch (ev.type) {
    case MapRequest: {
      Window w = ev.xmaprequest.window;
      auto it = clients.find(w);
      if (it != clients.end()) {
        if (it->second.mapped) XMapWindow(dpy, w);
        break;
      }
      XWindowAttributes a;
      if (!XGetWindowAttributes(dpy, w, &a)) break;
      if (!should_manage(w, a)) {
        XMapWindow(dpy, w);
        break;
      }
      manage(w, a, false);  // mapped once Dart has placed its frame
      break;
    }
    case ConfigureRequest: {
      XConfigureRequestEvent& e = ev.xconfigurerequest;
      auto it = clients.find(e.window);
      if (it == clients.end() || !it->second.mapped) {
        XWindowChanges wc;
        wc.x = e.x;
        wc.y = e.y;
        wc.width = e.width;
        wc.height = e.height;
        wc.border_width = 0;
        wc.sibling = e.above;
        wc.stack_mode = e.detail;
        unsigned long mask = e.value_mask;
        if (it != clients.end()) mask &= ~(CWSibling | CWStackMode);
        XConfigureWindow(dpy, e.window, mask, &wc);
      }
      if (it != clients.end()) {
        Client& c = it->second;
        if ((e.value_mask & (CWWidth | CWHeight)) &&
            ((e.value_mask & CWWidth && e.width != c.w) || (e.value_mask & CWHeight && e.height != c.h))) {
          if (!c.mapped) {
            if (e.value_mask & CWWidth) c.w = e.width;
            if (e.value_mask & CWHeight) c.h = e.height;
          }
          FlValue* m = fl_value_new_map();
          fl_value_set_string_take(m, "w", fl_value_new_int(e.value_mask & CWWidth ? e.width : c.w));
          fl_value_set_string_take(m, "h", fl_value_new_int(e.value_mask & CWHeight ? e.height : c.h));
          emit("configure", e.window, m);
        }
        if (c.mapped) send_configure_notify(c);
      }
      break;
    }
    case UnmapNotify:
      if (ev.xunmap.event == root || ev.xunmap.send_event) unmanage(ev.xunmap.window, false);
      break;
    case DestroyNotify:
      if (ev.xdestroywindow.event == root) unmanage(ev.xdestroywindow.window, true);
      break;
    case PropertyNotify: {
      Window w = ev.xproperty.window;
      if (!clients.count(w)) break;
      Atom at = ev.xproperty.atom;
      if (at == XA_WM_NAME || at == A_NET_WM_NAME) {
        FlValue* m = fl_value_new_map();
        fl_value_set_string_take(m, "title", fl_value_new_string(get_title(w).c_str()));
        emit("title", w, m);
      } else if (at == XA_WM_CLASS) {
        // set after mapping by some clients (nene-droidwm for Android apps)
        FlValue* m = fl_value_new_map();
        XClassHint hint;
        if (XGetClassHint(dpy, w, &hint)) {
          if (hint.res_class) {
            fl_value_set_string_take(m, "wmClass", fl_value_new_string(hint.res_class));
            XFree(hint.res_class);
          }
          if (hint.res_name) {
            fl_value_set_string_take(m, "wmInstance", fl_value_new_string(hint.res_name));
            XFree(hint.res_name);
          }
        }
        emit("class", w, m);
      } else if (at == A_NET_WM_ICON) {
        FlValue* icon = get_icon(w);
        if (icon) {
          FlValue* m = fl_value_new_map();
          fl_value_set_string_take(m, "icon", icon);
          emit("icon", w, m);
        }
      }
      break;
    }
    case ButtonPress: {
      Window w = ev.xbutton.window;
      XAllowEvents(dpy, ReplayPointer, ev.xbutton.time);
      if (clients.count(w)) {
        if (focused != w) focus_client(w);
        emit("clicked", w, nullptr);
      }
      break;
    }
    case ClientMessage: {
      Window w = ev.xclient.window;
      if (!clients.count(w)) break;
      if (ev.xclient.message_type == A_NET_ACTIVE) {
        emit("activate", w, nullptr);
      } else if (ev.xclient.message_type == A_NET_CLOSE) {
        XKillClient(dpy, w);
      } else if (ev.xclient.message_type == A_WM_CHANGE_STATE && ev.xclient.data.l[0] == IconicState) {
        emit("minimize", w, nullptr);
      } else if (ev.xclient.message_type == A_NET_WM_STATE) {
        // EWMH: data.l[0] = 0 remove / 1 add / 2 toggle, l[1..2] = states
        Atom a1 = ev.xclient.data.l[1], a2 = ev.xclient.data.l[2];
        if (a1 == A_NET_MAX_V || a1 == A_NET_MAX_H || a2 == A_NET_MAX_V || a2 == A_NET_MAX_H) {
          FlValue* m = fl_value_new_map();
          fl_value_set_string_take(m, "action", fl_value_new_int(ev.xclient.data.l[0]));
          emit("maximize", w, m);
        }
      }
      break;
    }
    default:
      break;
  }
}

void pump() {
  if (!dpy) return;
  while (dpy && XPending(dpy)) {
    XEvent ev;
    XNextEvent(dpy, &ev);
    handle(ev);
  }
  if (dpy) XFlush(dpy);
}

gboolean on_fd(gint, GIOCondition, gpointer) {
  pump();
  return G_SOURCE_CONTINUE;
}

// ------------------------------------------------------------------ methods

FlValue* error_result(const char* msg) {
  FlValue* r = fl_value_new_map();
  fl_value_set_string_take(r, "ok", fl_value_new_bool(false));
  fl_value_set_string_take(r, "error", fl_value_new_string(msg));
  return r;
}

FlValue* do_enable() {
  if (dpy) {
    FlValue* r = fl_value_new_map();
    fl_value_set_string_take(r, "ok", fl_value_new_bool(true));
    fl_value_set_string_take(r, "display", fl_value_new_string(DisplayString(dpy)));
    fl_value_set_string_take(r, "width", fl_value_new_int(DisplayWidth(dpy, DefaultScreen(dpy))));
    fl_value_set_string_take(r, "height", fl_value_new_int(DisplayHeight(dpy, DefaultScreen(dpy))));
    fl_value_set_string_take(r, "adopted", fl_value_new_int(0));
    return r;
  }
  GdkWindow* gw = gtk_widget_get_window(GTK_WIDGET(shell_window));
  if (!gw || !GDK_IS_X11_WINDOW(gw)) return error_result("The shell is not running on X11.");
  shell_xid = gdk_x11_window_get_xid(gw);

  dpy = XOpenDisplay(nullptr);
  if (!dpy) return error_result("Cannot open the X display.");
  if (!handler_installed) {
    prev_handler = XSetErrorHandler(on_x_error);
    handler_installed = true;
  }
  root = DefaultRootWindow(dpy);
  {
    int ev = 0, err = 0, major = 0, minor = 2;
    have_composite = XCompositeQueryExtension(dpy, &ev, &err) &&
                     XCompositeQueryVersion(dpy, &major, &minor) && (major > 0 || minor >= 2);
  }
  intern_atoms();
  last_error = 0;
  XSelectInput(dpy, root, SubstructureRedirectMask | SubstructureNotifyMask | PropertyChangeMask);
  XSync(dpy, False);
  if (last_error == BadAccess) {
    XCloseDisplay(dpy);
    dpy = nullptr;
    return error_result("Another window manager is already running on this display.");
  }

  // EWMH: announce ourselves.
  check_win = XCreateSimpleWindow(dpy, root, kOffscreen, kOffscreen, 1, 1, 0, 0, 0);
  XChangeProperty(dpy, check_win, A_NET_CHECK, XA_WINDOW, 32, PropModeReplace,
                  reinterpret_cast<unsigned char*>(&check_win), 1);
  XChangeProperty(dpy, root, A_NET_CHECK, XA_WINDOW, 32, PropModeReplace,
                  reinterpret_cast<unsigned char*>(&check_win), 1);
  const char* name = "NeneLinuxSystem";
  XChangeProperty(dpy, check_win, A_NET_WM_NAME, A_UTF8, 8, PropModeReplace,
                  reinterpret_cast<const unsigned char*>(name), strlen(name));
  Atom supported[] = {A_NET_SUPPORTED, A_NET_CHECK, A_NET_ACTIVE, A_NET_CLIENT_LIST,
                      A_NET_CLOSE, A_NET_WM_NAME, A_NET_WM_ICON, A_NET_WM_PID, A_NET_WM_TYPE,
                      A_NET_MAX_V, A_NET_MAX_H};
  XChangeProperty(dpy, root, A_NET_SUPPORTED, XA_ATOM, 32, PropModeReplace,
                  reinterpret_cast<unsigned char*>(supported), sizeof(supported) / sizeof(Atom));

  // Adopt clients that were already on screen.
  int adopted = 0;
  Window r, p, *kids = nullptr;
  unsigned int nkids = 0;
  if (XQueryTree(dpy, root, &r, &p, &kids, &nkids)) {
    for (unsigned int i = 0; i < nkids; i++) {
      XWindowAttributes a;
      if (!XGetWindowAttributes(dpy, kids[i], &a)) continue;
      if (a.map_state != IsViewable || !should_manage(kids[i], a)) continue;
      manage(kids[i], a, true);
      adopted++;
    }
    if (kids) XFree(kids);
  }

  fd_watch = g_unix_fd_add(ConnectionNumber(dpy), G_IO_IN, on_fd, nullptr);
  pump();

  FlValue* res = fl_value_new_map();
  fl_value_set_string_take(res, "ok", fl_value_new_bool(true));
  fl_value_set_string_take(res, "display", fl_value_new_string(DisplayString(dpy)));
  fl_value_set_string_take(res, "width", fl_value_new_int(DisplayWidth(dpy, DefaultScreen(dpy))));
  fl_value_set_string_take(res, "height", fl_value_new_int(DisplayHeight(dpy, DefaultScreen(dpy))));
  fl_value_set_string_take(res, "adopted", fl_value_new_int(adopted));
  return res;
}

void do_disable() {
  if (!dpy) return;
  for (auto& kv : clients) {
    Client& c = kv.second;
    if (!c.visible) XMoveWindow(dpy, c.win, c.x, c.y);
    XUngrabButton(dpy, AnyButton, AnyModifier, c.win);
    XSelectInput(dpy, c.win, 0);
  }
  clients.clear();
  XDeleteProperty(dpy, root, A_NET_CHECK);
  XDeleteProperty(dpy, root, A_NET_SUPPORTED);
  XDeleteProperty(dpy, root, A_NET_CLIENT_LIST);
  XDeleteProperty(dpy, root, A_NET_ACTIVE);
  if (check_win) XDestroyWindow(dpy, check_win);
  check_win = 0;
  XSelectInput(dpy, root, 0);
  XSetInputFocus(dpy, PointerRoot, RevertToPointerRoot, CurrentTime);
  XSync(dpy, False);
  if (fd_watch) g_source_remove(fd_watch);
  fd_watch = 0;
  XCloseDisplay(dpy);
  dpy = nullptr;
  focused = 0;
}

void do_place(Window w, int x, int y, int width, int height) {
  auto it = clients.find(w);
  if (it == clients.end()) return;
  Client& c = it->second;
  c.x = x;
  c.y = y;
  c.w = std::max(1, width);
  c.h = std::max(1, height);
  if (c.visible)
    XMoveResizeWindow(dpy, w, c.x, c.y, c.w, c.h);
  else
    XMoveResizeWindow(dpy, w, kOffscreen, kOffscreen, c.w, c.h);
  if (!c.mapped) {
    c.mapped = true;
    set_wm_state(w, NormalState);
    XMapRaised(dpy, w);
    if (c.visible) focus_client(w);
  }
}

void do_show(Window w, bool visible) {
  auto it = clients.find(w);
  if (it == clients.end()) return;
  Client& c = it->second;
  if (c.visible == visible) return;
  c.visible = visible;
  XMoveWindow(dpy, w, visible ? c.x : kOffscreen, visible ? c.y : kOffscreen);
  if (!visible && focused == w) focus_shell();
}

void do_close(Window w) {
  if (!clients.count(w)) return;
  Atom* protos = nullptr;
  int n = 0;
  bool can_delete = false;
  if (XGetWMProtocols(dpy, w, &protos, &n)) {
    for (int i = 0; i < n; i++)
      if (protos[i] == A_WM_DELETE) can_delete = true;
    XFree(protos);
  }
  if (can_delete) {
    XEvent e;
    memset(&e, 0, sizeof(e));
    e.xclient.type = ClientMessage;
    e.xclient.window = w;
    e.xclient.message_type = A_WM_PROTOCOLS;
    e.xclient.format = 32;
    e.xclient.data.l[0] = A_WM_DELETE;
    e.xclient.data.l[1] = CurrentTime;
    XSendEvent(dpy, w, False, NoEventMask, &e);
  } else {
    XKillClient(dpy, w);
  }
}

FlValue* do_snapshot(Window w) {
  auto it = clients.find(w);
  if (it == clients.end() || !it->second.visible || !it->second.mapped) return fl_value_new_null();
  XWindowAttributes a;
  if (!XGetWindowAttributes(dpy, w, &a) || a.map_state != IsViewable) return fl_value_new_null();
  last_error = 0;
  XImage* img = XGetImage(dpy, w, 0, 0, a.width, a.height, AllPlanes, ZPixmap);
  if (!img) return fl_value_new_null();
  FlValue* out = fl_value_new_null();
  if (img->bits_per_pixel == 32) {
    std::vector<uint8_t> rgba(static_cast<size_t>(a.width) * a.height * 4);
    for (int y = 0; y < a.height; y++) {
      const uint32_t* row = reinterpret_cast<const uint32_t*>(img->data + y * img->bytes_per_line);
      for (int x = 0; x < a.width; x++) {
        uint32_t px = row[x];
        size_t o = (static_cast<size_t>(y) * a.width + x) * 4;
        rgba[o + 0] = (px >> 16) & 0xff;
        rgba[o + 1] = (px >> 8) & 0xff;
        rgba[o + 2] = px & 0xff;
        rgba[o + 3] = 0xff;
      }
    }
    fl_value_unref(out);
    out = fl_value_new_map();
    fl_value_set_string_take(out, "w", fl_value_new_int(a.width));
    fl_value_set_string_take(out, "h", fl_value_new_int(a.height));
    fl_value_set_string_take(out, "pixels", fl_value_new_uint8_list(rgba.data(), rgba.size()));
  }
  XDestroyImage(img);
  return out;
}

FlValue* do_info() {
  FlValue* r = fl_value_new_map();
  fl_value_set_string_take(r, "enabled", fl_value_new_bool(dpy != nullptr));
  fl_value_set_string_take(r, "wm", fl_value_new_string("NeneLinuxSystem"));
  fl_value_set_string_take(r, "clients", fl_value_new_int(static_cast<int64_t>(clients.size())));
  if (dpy) {
    fl_value_set_string_take(r, "display", fl_value_new_string(DisplayString(dpy)));
    fl_value_set_string_take(r, "vendor", fl_value_new_string(ServerVendor(dpy)));
    fl_value_set_string_take(r, "release", fl_value_new_int(VendorRelease(dpy)));
    fl_value_set_string_take(r, "width", fl_value_new_int(DisplayWidth(dpy, DefaultScreen(dpy))));
    fl_value_set_string_take(r, "height", fl_value_new_int(DisplayHeight(dpy, DefaultScreen(dpy))));
    fl_value_set_string_take(r, "depth", fl_value_new_int(DefaultDepth(dpy, DefaultScreen(dpy))));
  }
  return r;
}

int64_t arg_int(FlValue* args, const char* key) {
  if (!args || fl_value_get_type(args) != FL_VALUE_TYPE_MAP) return 0;
  FlValue* v = fl_value_lookup_string(args, key);
  if (!v) return 0;
  switch (fl_value_get_type(v)) {
    case FL_VALUE_TYPE_INT:
      return fl_value_get_int(v);
    case FL_VALUE_TYPE_FLOAT:
      return static_cast<int64_t>(fl_value_get_float(v));
    case FL_VALUE_TYPE_BOOL:
      return fl_value_get_bool(v) ? 1 : 0;
    default:
      return 0;
  }
}

void method_call_cb(FlMethodChannel*, FlMethodCall* call, gpointer) {
  const gchar* m = fl_method_call_get_name(call);
  FlValue* args = fl_method_call_get_args(call);
  g_autoptr(FlValue) result = nullptr;
  bool known = true;
  Window w = static_cast<Window>(arg_int(args, "id"));

  if (strcmp(m, "enable") == 0) {
    result = do_enable();
  } else if (strcmp(m, "info") == 0) {
    result = do_info();
  } else if (!dpy) {
    result = fl_value_new_null();  // everything else needs the WM running
  } else if (strcmp(m, "disable") == 0) {
    do_disable();
  } else if (strcmp(m, "place") == 0) {
    do_place(w, arg_int(args, "x"), arg_int(args, "y"), arg_int(args, "w"), arg_int(args, "h"));
  } else if (strcmp(m, "show") == 0) {
    do_show(w, arg_int(args, "visible") != 0);
  } else if (strcmp(m, "focus") == 0) {
    if (clients.count(w)) focus_client(w);
  } else if (strcmp(m, "focusShell") == 0) {
    focus_shell();
  } else if (strcmp(m, "close") == 0) {
    do_close(w);
  } else if (strcmp(m, "kill") == 0) {
    if (clients.count(w)) XKillClient(dpy, w);
  } else if (strcmp(m, "snapshot") == 0) {
    result = do_snapshot(w);
  } else {
    known = false;
  }
  if (dpy) pump();

  g_autoptr(FlMethodResponse) response = nullptr;
  if (!known) {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  } else {
    if (result == nullptr) result = fl_value_new_null();
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(result));
  }
  fl_method_call_respond(call, response, nullptr);
}

}  // namespace

void nene_x11_register(FlView* view, GtkWindow* window) {
  shell_window = window;
  FlEngine* engine = fl_view_get_engine(view);
  FlBinaryMessenger* messenger = fl_engine_get_binary_messenger(engine);
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  channel = fl_method_channel_new(messenger, "nene/x11", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(channel, method_call_cb, nullptr, nullptr);
}
