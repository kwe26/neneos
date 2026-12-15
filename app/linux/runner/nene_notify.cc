#include "nene_notify.h"

#include <gdk-pixbuf/gdk-pixbuf.h>
#include <gio/gio.h>
#include <glib/gstdio.h>

#include <cstring>
#include <string>

// A desktop notification server (org.freedesktop.Notifications, spec 1.2) on
// the session bus, so Linux apps (and Android apps through ATL, whose
// notifications GLib sends there) show NeneOS toasts. Each Notify goes to Dart
// as "notify" {id, app, icon, image, summary, body, actions, urgency,
// timeout, desktopEntry}; Dart calls back "closed" {id, reason} and
// "action" {id, key}, which become the spec's signals.

namespace {

FlMethodChannel* channel = nullptr;
GDBusConnection* bus = nullptr;
guint next_id = 1;
std::string image_dir;

const char kXml[] = R"(<node>
  <interface name="org.freedesktop.Notifications">
    <method name="GetCapabilities"><arg direction="out" type="as"/></method>
    <method name="Notify">
      <arg direction="in" type="s" name="app_name"/>
      <arg direction="in" type="u" name="replaces_id"/>
      <arg direction="in" type="s" name="app_icon"/>
      <arg direction="in" type="s" name="summary"/>
      <arg direction="in" type="s" name="body"/>
      <arg direction="in" type="as" name="actions"/>
      <arg direction="in" type="a{sv}" name="hints"/>
      <arg direction="in" type="i" name="expire_timeout"/>
      <arg direction="out" type="u" name="id"/>
    </method>
    <method name="CloseNotification"><arg direction="in" type="u" name="id"/></method>
    <method name="GetServerInformation">
      <arg direction="out" type="s" name="name"/>
      <arg direction="out" type="s" name="vendor"/>
      <arg direction="out" type="s" name="version"/>
      <arg direction="out" type="s" name="spec_version"/>
    </method>
    <signal name="NotificationClosed"><arg type="u" name="id"/><arg type="u" name="reason"/></signal>
    <signal name="ActionInvoked"><arg type="u" name="id"/><arg type="s" name="action_key"/></signal>
  </interface>
</node>)";

void send(const char* method, FlValue* args) {
  if (channel) fl_method_channel_invoke_method(channel, method, args, nullptr, nullptr, nullptr);
}

// image-data / icon_data hint: (iiibiiay) raw pixels -> a PNG file Dart can show.
std::string save_image(GVariant* v, guint id) {
  if (!v || !g_variant_is_of_type(v, G_VARIANT_TYPE("(iiibiiay)"))) return "";
  gint32 w, h, stride, bits, channels;
  gboolean alpha;
  g_autoptr(GVariant) data = nullptr;
  g_variant_get(v, "(iiibii@ay)", &w, &h, &stride, &alpha, &bits, &channels, &data);
  gsize len = 0;
  const guchar* px = static_cast<const guchar*>(g_variant_get_fixed_array(data, &len, 1));
  if (w <= 0 || h <= 0 || w > 4096 || h > 4096 || bits != 8 || (channels != 3 && channels != 4) ||
      stride < w * channels || len < static_cast<gsize>(stride) * (h - 1) + w * channels)
    return "";
  g_autoptr(GBytes) bytes = g_bytes_new(px, len);
  g_autoptr(GdkPixbuf) pb = gdk_pixbuf_new_from_bytes(bytes, GDK_COLORSPACE_RGB, alpha, 8, w, h, stride);
  if (!pb) return "";
  if (image_dir.empty()) {
    const char* rt = g_get_user_runtime_dir();
    image_dir = std::string(rt ? rt : g_get_tmp_dir()) + "/nene-notify";
    g_mkdir_with_parents(image_dir.c_str(), 0700);
  }
  std::string path = image_dir + "/" + std::to_string(id) + "-" + std::to_string(g_get_monotonic_time()) + ".png";
  if (!gdk_pixbuf_save(pb, path.c_str(), "png", nullptr, nullptr)) return "";
  return path;
}

std::string hint_string(GVariant* hints, const char* key) {
  const char* s = nullptr;
  if (g_variant_lookup(hints, key, "&s", &s) && s) return s;
  return "";
}

void method_call(GDBusConnection*, const gchar*, const gchar*, const gchar*, const gchar* method,
                 GVariant* params, GDBusMethodInvocation* inv, gpointer) {
  if (g_strcmp0(method, "GetCapabilities") == 0) {
    const gchar* caps[] = {"body", "actions", "icon-static", "persistence", nullptr};
    g_dbus_method_invocation_return_value(inv, g_variant_new("(^as)", caps));
  } else if (g_strcmp0(method, "GetServerInformation") == 0) {
    g_dbus_method_invocation_return_value(inv, g_variant_new("(ssss)", "NeneOS", "NeneOS", "1.1", "1.2"));
  } else if (g_strcmp0(method, "CloseNotification") == 0) {
    guint id;
    g_variant_get(params, "(u)", &id);
    g_autoptr(FlValue) m = fl_value_new_map();
    fl_value_set_string_take(m, "id", fl_value_new_int(id));
    send("close", m);
    g_dbus_method_invocation_return_value(inv, nullptr);
  } else if (g_strcmp0(method, "Notify") == 0) {
    const gchar *app, *icon, *summary, *body;
    guint replaces;
    gint32 timeout;
    g_autoptr(GVariantIter) actions = nullptr;
    g_autoptr(GVariant) hints = nullptr;
    g_variant_get(params, "(&su&s&s&sas@a{sv}i)", &app, &replaces, &icon, &summary, &body, &actions, &hints,
                  &timeout);
    guint id = replaces ? replaces : next_id++;
    g_autoptr(FlValue) m = fl_value_new_map();
    fl_value_set_string_take(m, "id", fl_value_new_int(id));
    fl_value_set_string_take(m, "app", fl_value_new_string(app));
    fl_value_set_string_take(m, "icon", fl_value_new_string(icon));
    fl_value_set_string_take(m, "summary", fl_value_new_string(summary));
    fl_value_set_string_take(m, "body", fl_value_new_string(body));
    fl_value_set_string_take(m, "timeout", fl_value_new_int(timeout));
    FlValue* list = fl_value_new_list();
    const gchar* a;
    while (g_variant_iter_next(actions, "&s", &a)) fl_value_append_take(list, fl_value_new_string(a));
    fl_value_set_string_take(m, "actions", list);
    guchar urgency = 1;
    g_variant_lookup(hints, "urgency", "y", &urgency);
    fl_value_set_string_take(m, "urgency", fl_value_new_int(urgency));
    fl_value_set_string_take(m, "desktopEntry", fl_value_new_string(hint_string(hints, "desktop-entry").c_str()));
    std::string image;
    for (const char* key : {"image-data", "image_data", "icon_data"}) {
      g_autoptr(GVariant) v = g_variant_lookup_value(hints, key, nullptr);
      if (v) {
        image = save_image(v, id);
        break;
      }
    }
    if (image.empty()) image = hint_string(hints, "image-path");
    if (image.empty()) image = hint_string(hints, "image_path");
    fl_value_set_string_take(m, "image", fl_value_new_string(image.c_str()));
    send("notify", m);
    g_dbus_method_invocation_return_value(inv, g_variant_new("(u)", id));
  } else {
    g_dbus_method_invocation_return_dbus_error(inv, "org.freedesktop.DBus.Error.UnknownMethod", method);
  }
}

const GDBusInterfaceVTable kVTable = {method_call, nullptr, nullptr, {}};

void bus_acquired(GDBusConnection* conn, const gchar*, gpointer) {
  bus = conn;
  g_autoptr(GError) err = nullptr;
  g_autoptr(GDBusNodeInfo) info = g_dbus_node_info_new_for_xml(kXml, &err);
  if (!info) return;
  g_dbus_connection_register_object(conn, "/org/freedesktop/Notifications", info->interfaces[0], &kVTable,
                                    nullptr, nullptr, &err);
  if (err) g_warning("notifications: %s", err->message);
}

void name_lost(GDBusConnection*, const gchar* name, gpointer) {
  g_warning("notifications: couldn't own %s (another notification server is running?)", name);
}

void emit(const char* signal, GVariant* params) {
  if (bus)
    g_dbus_connection_emit_signal(bus, nullptr, "/org/freedesktop/Notifications", "org.freedesktop.Notifications",
                                  signal, params, nullptr);
}

void method_from_dart(FlMethodChannel*, FlMethodCall* call, gpointer) {
  const gchar* name = fl_method_call_get_name(call);
  FlValue* args = fl_method_call_get_args(call);
  FlValue* idv = args && fl_value_get_type(args) == FL_VALUE_TYPE_MAP ? fl_value_lookup_string(args, "id") : nullptr;
  guint id = idv && fl_value_get_type(idv) == FL_VALUE_TYPE_INT ? fl_value_get_int(idv) : 0;
  if (g_strcmp0(name, "closed") == 0 && id) {
    FlValue* r = fl_value_lookup_string(args, "reason");
    guint reason = r && fl_value_get_type(r) == FL_VALUE_TYPE_INT ? fl_value_get_int(r) : 2;
    emit("NotificationClosed", g_variant_new("(uu)", id, reason));
  } else if (g_strcmp0(name, "action") == 0 && id) {
    FlValue* k = fl_value_lookup_string(args, "key");
    if (k && fl_value_get_type(k) == FL_VALUE_TYPE_STRING) {
      emit("ActionInvoked", g_variant_new("(us)", id, fl_value_get_string(k)));
    }
  } else if (g_strcmp0(name, "forget") == 0) {
    // an image file Dart no longer shows
    FlValue* p = fl_value_lookup_string(args, "path");
    const std::string prefix = image_dir + "/";
    if (p && fl_value_get_type(p) == FL_VALUE_TYPE_STRING && !image_dir.empty() &&
        g_str_has_prefix(fl_value_get_string(p), prefix.c_str()) && !strstr(fl_value_get_string(p), ".."))
      g_unlink(fl_value_get_string(p));
  }
  fl_method_call_respond_success(call, nullptr, nullptr);
}

}  // namespace

void nene_notify_register(FlView* view) {
  FlEngine* engine = fl_view_get_engine(view);
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  channel = fl_method_channel_new(fl_engine_get_binary_messenger(engine), "nene/notify", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(channel, method_from_dart, nullptr, nullptr);
  g_bus_own_name(G_BUS_TYPE_SESSION, "org.freedesktop.Notifications", G_BUS_NAME_OWNER_FLAGS_REPLACE, bus_acquired,
                 nullptr, name_lost, nullptr, nullptr);
}
