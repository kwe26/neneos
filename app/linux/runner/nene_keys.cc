#include "nene_keys.h"

#include <X11/XF86keysym.h>
#include <X11/XKBlib.h>
#include <X11/keysym.h>
#include <X11/Xlib.h>
#include <gdk/gdkx.h>

#include <string>
#include <utility>
#include <vector>

// Hardware keys (volume, brightness, media, Fn combinations) are grabbed on
// the root window so they reach the shell whichever window has the keyboard,
// including X11 apps. Each press goes to Dart as "key" {name}; Caps Lock and
// Num Lock changes come as "indicator" {caps, num}.
//
// Alt+Tab (and Alt+Shift+Tab) open the window switcher: the first press grabs
// the whole keyboard until Alt is released, so the switcher works whichever
// window had the keyboard. Dart gets "switch" {step: 1|-1}, then
// "switchCommit" (Alt released, Enter) or "switchCancel" (Esc).

namespace {

FlMethodChannel* channel = nullptr;
Display* dpy = nullptr;
Window root = 0;
int xkb_event = -1;
unsigned prev_indicators = 0;
std::vector<std::pair<KeyCode, const char*>> keys;
KeyCode tab_code = 0;
bool switching = false;

const std::pair<KeySym, const char*> kKeys[] = {
    {XF86XK_AudioRaiseVolume, "volumeUp"},
    {XF86XK_AudioLowerVolume, "volumeDown"},
    {XF86XK_AudioMute, "mute"},
    {XF86XK_AudioMicMute, "micMute"},
    {XF86XK_MonBrightnessUp, "brightnessUp"},
    {XF86XK_MonBrightnessDown, "brightnessDown"},
    {XF86XK_KbdBrightnessUp, "kbdUp"},
    {XF86XK_KbdBrightnessDown, "kbdDown"},
    {XF86XK_KbdLightOnOff, "kbdToggle"},
    {XF86XK_TouchpadToggle, "touchpadToggle"},
    {XF86XK_TouchpadOn, "touchpadOn"},
    {XF86XK_TouchpadOff, "touchpadOff"},
    {XF86XK_WLAN, "airplane"},
    {XF86XK_RFKill, "airplane"},
    {XF86XK_Display, "display"},
    {XF86XK_AudioPlay, "play"},
    {XF86XK_AudioPause, "pause"},
    {XF86XK_AudioStop, "stop"},
    {XF86XK_AudioNext, "next"},
    {XF86XK_AudioPrev, "previous"},
    {XF86XK_Calculator, "calculator"},
    {XF86XK_Explorer, "files"},
    {XF86XK_MyComputer, "files"},
    {XF86XK_HomePage, "browser"},
    {XF86XK_WWW, "browser"},
    {XF86XK_Search, "search"},
    {XF86XK_ScreenSaver, "lock"},
    {XF86XK_Tools, "settings"},
};

void send(const char* method, FlValue* args) {
  if (channel) fl_method_channel_invoke_method(channel, method, args, nullptr, nullptr, nullptr);
}

int ignore_errors(Display*, XErrorEvent*) { return 0; }

void send_step(int step) {
  g_autoptr(FlValue) m = fl_value_new_map();
  fl_value_set_string_take(m, "step", fl_value_new_int(step));
  send("switch", m);
}

bool alt_down() {
  char keymap[32];
  XQueryKeymap(dpy, keymap);
  for (KeySym s : {XK_Alt_L, XK_Alt_R, XK_Meta_L, XK_Meta_R}) {
    KeyCode c = XKeysymToKeycode(dpy, s);
    if (c && (keymap[c / 8] & (1 << (c % 8)))) return true;
  }
  return false;
}

void end_switch(const char* method, Time t) {
  if (!switching) return;
  switching = false;
  XUngrabKeyboard(dpy, t);
  XFlush(dpy);
  send(method, nullptr);
}

// While the switcher holds the keyboard: Tab/arrows move, Alt up commits.
bool switch_event(XEvent* ev) {
  if (ev->type != KeyPress && ev->type != KeyRelease) return false;
  KeySym sym = XkbKeycodeToKeysym(dpy, ev->xkey.keycode, 0, 0);
  if (ev->type == KeyRelease) {
    if (sym == XK_Alt_L || sym == XK_Alt_R || sym == XK_Meta_L || sym == XK_Meta_R) {
      end_switch("switchCommit", ev->xkey.time);
    }
    return true;
  }
  bool shift = (ev->xkey.state & ShiftMask) != 0;
  switch (sym) {
    case XK_Tab:
    case XK_ISO_Left_Tab:
      send_step(shift ? -1 : 1);
      break;
    case XK_Right:
    case XK_Down:
      send_step(1);
      break;
    case XK_Left:
    case XK_Up:
      send_step(-1);
      break;
    case XK_Escape:
      end_switch("switchCancel", ev->xkey.time);
      break;
    case XK_Return:
    case XK_KP_Enter:
    case XK_space:
      end_switch("switchCommit", ev->xkey.time);
      break;
    default:
      break;
  }
  return true;
}

GdkFilterReturn filter(GdkXEvent* gx, GdkEvent*, gpointer) {
  XEvent* ev = static_cast<XEvent*>(gx);
  if (switching && switch_event(ev)) return GDK_FILTER_REMOVE;
  if (ev->type == KeyPress && ev->xkey.window == root && tab_code && ev->xkey.keycode == tab_code &&
      (ev->xkey.state & Mod1Mask)) {
    if (XGrabKeyboard(dpy, root, False, GrabModeAsync, GrabModeAsync, ev->xkey.time) == GrabSuccess) {
      switching = true;
      send_step((ev->xkey.state & ShiftMask) ? -1 : 1);
      // a quick Alt+Tab tap: Alt may already be up
      if (!alt_down()) end_switch("switchCommit", ev->xkey.time);
    }
    return GDK_FILTER_REMOVE;
  }
  if (ev->type == KeyRelease && ev->xkey.window == root && tab_code && ev->xkey.keycode == tab_code) {
    return GDK_FILTER_REMOVE;
  }
  if (ev->type == KeyPress && ev->xkey.window == root) {
    for (const auto& k : keys) {
      if (k.first == ev->xkey.keycode) {
        g_autoptr(FlValue) m = fl_value_new_map();
        fl_value_set_string_take(m, "name", fl_value_new_string(k.second));
        fl_value_set_string_take(m, "shift", fl_value_new_bool((ev->xkey.state & ShiftMask) != 0));
        send("key", m);
        return GDK_FILTER_REMOVE;
      }
    }
  } else if (ev->type == KeyRelease && ev->xkey.window == root) {
    for (const auto& k : keys) {
      if (k.first == ev->xkey.keycode) return GDK_FILTER_REMOVE;
    }
  } else if (xkb_event >= 0 && ev->type == xkb_event) {
    XkbEvent* xe = reinterpret_cast<XkbEvent*>(ev);
    if (xe->any.xkb_type == XkbIndicatorStateNotify) {
      unsigned state = xe->indicators.state;
      if (state != prev_indicators) {
        prev_indicators = state;
        g_autoptr(FlValue) m = fl_value_new_map();
        // core keyboard: indicator 0 is Caps Lock, 1 is Num Lock
        fl_value_set_string_take(m, "caps", fl_value_new_bool(state & 1));
        fl_value_set_string_take(m, "num", fl_value_new_bool(state & 2));
        send("indicator", m);
      }
    }
  }
  return GDK_FILTER_CONTINUE;
}

void grab_all() {
  XErrorHandler old = XSetErrorHandler(ignore_errors);  // another client may hold a grab
  keys.clear();
  for (const auto& k : kKeys) {
    KeyCode code = XKeysymToKeycode(dpy, k.first);
    if (code == 0) continue;
    keys.emplace_back(code, k.second);
    XGrabKey(dpy, code, AnyModifier, root, False, GrabModeAsync, GrabModeAsync);
  }
  // Alt+Tab, Alt+Shift+Tab, whatever Caps Lock / Num Lock are doing
  tab_code = XKeysymToKeycode(dpy, XK_Tab);
  if (tab_code) {
    for (unsigned locks : {0u, (unsigned)LockMask, (unsigned)Mod2Mask, (unsigned)(LockMask | Mod2Mask)}) {
      for (unsigned mods : {(unsigned)Mod1Mask, (unsigned)(Mod1Mask | ShiftMask)}) {
        XGrabKey(dpy, tab_code, mods | locks, root, False, GrabModeAsync, GrabModeAsync);
      }
    }
  }
  XSync(dpy, False);
  XSetErrorHandler(old);
}

}  // namespace

void nene_keys_register(FlView* view) {
  GdkDisplay* gd = gdk_display_get_default();
  if (!gd || !GDK_IS_X11_DISPLAY(gd)) return;
  dpy = gdk_x11_display_get_xdisplay(gd);
  root = DefaultRootWindow(dpy);

  FlEngine* engine = fl_view_get_engine(view);
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  channel = fl_method_channel_new(fl_engine_get_binary_messenger(engine), "nene/keys", FL_METHOD_CODEC(codec));

  grab_all();

  int opcode, error_base, major = XkbMajorVersion, minor = XkbMinorVersion;
  if (XkbQueryExtension(dpy, &opcode, &xkb_event, &error_base, &major, &minor)) {
    XkbSelectEvents(dpy, XkbUseCoreKbd, XkbIndicatorStateNotifyMask, XkbIndicatorStateNotifyMask);
    XkbGetIndicatorState(dpy, XkbUseCoreKbd, &prev_indicators);
  } else {
    xkb_event = -1;
  }
  // all windows (nullptr): key grabs report on the root window, Xkb events
  // aren't tied to one
  gdk_window_add_filter(nullptr, filter, nullptr);
}
