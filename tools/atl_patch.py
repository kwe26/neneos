#!/usr/bin/env python3
"""NeneOS changes to Android Translation Layer's main.c (applied by build-atl.sh).
  - --install-internal also writes <pkg>.label and <pkg>.png|svg next to the
    installed apk, for the shell's app list (upstream uses a portal for this)
  - the window title is the app's label
  - SIGUSR1, Alt+Left and the mouse back button press Android's Back (the
    NeneOS window caption has the back button; ATL's own title bar is off)
"""
import sys
p = sys.argv[1]
s = open(p).read()
if 'NeneOS' in s:
    sys.exit(0)
def rep(a, b):
    global s
    assert s.count(a) == 1, a[:60]
    s = s.replace(a, b, 1)
rep("""		XdpPortal *portal = xdp_portal_new();
""", """		/* NeneOS: --install-internal needs no portal (and the session may have none) */
		XdpPortal *portal = d->install_internal ? NULL : xdp_portal_new();
""")
rep("""		GVariant *icon_serialized = NULL;
		if (!d->install_internal) {""", """		GVariant *icon_serialized = NULL;
		if (d->install_internal) {
			/* NeneOS: label and icon next to the installed apk, for the shell's app list */
			char *base = g_build_filename(app_data_dir_base, "_installed_apks_", package_name, NULL);
			char *label_path = g_strdup_printf("%s.label", base);
			g_mkdir_with_parents(g_path_get_dirname(label_path), 0755);
			g_file_set_contents(label_path, app_label ? app_label : package_name, -1, NULL);
			if (app_icon_path && !g_str_has_suffix(app_icon_path, ".xml")) {
				extract_from_apk(app_icon_path, app_icon_path);
				char *src_path = g_strdup_printf("%s/%s", app_data_dir, app_icon_path);
				char *icon_path = g_strdup_printf("%s.png", base);
				gchar *contents; gsize len;
				if (g_file_get_contents(src_path, &contents, &len, NULL))
					g_file_set_contents(icon_path, contents, len, NULL);
			} else {
				_SET_STATIC_BOOL_FIELD(_CACHED_CLASS(VectorDrawable), "direct_draw_override", true);
				GdkPaintable *icon_paintable = _PTR(J__Application__get_app_icon_paintable(env, application_object));
				if (icon_paintable) {
					char *icon_path = g_strdup_printf("%s.svg", base);
					cairo_surface_t *svg_surface = cairo_svg_surface_create(icon_path, 108, 108);
					cairo_t *cr = cairo_create(svg_surface);
					GdkSnapshot *snapshot = gtk_snapshot_new();
					gdk_paintable_snapshot(icon_paintable, snapshot, 108, 108);
					GskRenderNode *node = gtk_snapshot_to_node(snapshot);
					if (node) { gsk_render_node_draw(node, cr); gsk_render_node_unref(node); }
					g_object_unref(snapshot);
					cairo_destroy(cr);
					cairo_surface_destroy(svg_surface);
				}
			}
			printf("NENE_LABEL=%s\\nNENE_PACKAGE=%s\\n", app_label ? app_label : package_name, package_name);
		}
		if (!d->install_internal) {""")
rep("""	if (!d->apk_instrumentation_class)
		gtk_window_set_title(GTK_WINDOW(window), package_name);""", """	if (!d->apk_instrumentation_class) {
		jstring label_jstr = J__Application__get_app_label(env, application_object);
		const char *label = label_jstr ? _CSTRING(label_jstr) : NULL;
		if ((*env)->ExceptionCheck(env))
			(*env)->ExceptionDescribe(env);
		gtk_window_set_title(GTK_WINDOW(window), label && *label ? label : package_name);
	}""")
rep("""	gtk_widget_add_controller(window, GTK_EVENT_CONTROLLER(drop_target));
	gtk_window_present(GTK_WINDOW(window));""", """	gtk_widget_add_controller(window, GTK_EVENT_CONTROLLER(drop_target));
	g_unix_signal_add(SIGUSR1, nene_back_signal, NULL);
	GtkEventController *nene_keys = gtk_event_controller_key_new();
	gtk_event_controller_set_propagation_phase(nene_keys, GTK_PHASE_CAPTURE);
	g_signal_connect(nene_keys, "key-pressed", G_CALLBACK(nene_back_key), NULL);
	gtk_widget_add_controller(window, nene_keys);
	GtkGesture *nene_click = gtk_gesture_click_new();
	gtk_gesture_single_set_button(GTK_GESTURE_SINGLE(nene_click), 8);
	gtk_event_controller_set_propagation_phase(GTK_EVENT_CONTROLLER(nene_click), GTK_PHASE_CAPTURE);
	g_signal_connect(nene_click, "pressed", G_CALLBACK(nene_back_click), NULL);
	gtk_widget_add_controller(window, GTK_EVENT_CONTROLLER(nene_click));
	gtk_window_present(GTK_WINDOW(window));""")
rep("""static void open(GtkApplication *app, GFile **files, gint nfiles, const gchar *hint, struct jni_callback_data *d)""", """/* NeneOS: ways to press Android's Back without ATL's own title bar */
static gboolean nene_back_signal(gpointer data)
{
	current_activity_back_pressed();
	return G_SOURCE_CONTINUE;
}
static gboolean nene_back_key(GtkEventControllerKey *c, guint keyval, guint keycode, GdkModifierType state, gpointer data)
{
	if (keyval == GDK_KEY_Back || (keyval == GDK_KEY_Left && (state & GDK_ALT_MASK))) {
		current_activity_back_pressed();
		return TRUE;
	}
	return FALSE;
}
static void nene_back_click(GtkGestureClick *g, int n, double x, double y, gpointer data)
{
	current_activity_back_pressed();
}

static void open(GtkApplication *app, GFile **files, gint nfiles, const gchar *hint, struct jni_callback_data *d)""")
# after main.c's own includes (it defines _GNU_SOURCE first); glib-unix.h
# would pull in <fcntl.h>, whose open() clashes with main.c's static open()
rep('#include "back_button.h"\n', '#include "back_button.h"\n'
    '#include "../api-impl-jni/app/android_app_Activity.h"\n'
    '#include <signal.h>\n#include <cairo-svg.h>\n'
    'guint g_unix_signal_add(gint signum, GSourceFunc handler, gpointer user_data);\n')
open(p, 'w').write(s)
