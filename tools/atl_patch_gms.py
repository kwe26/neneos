#!/usr/bin/env python3
"""NeneOS changes to Android Translation Layer for Google Play services
(microG), applied by build-atl.sh to the ATL checkout given as argv[1]:

  - Build.VERSION.SDK_INT has a floor, the system property atl.sdk_int_min
    (atl-run sets 21 when microG is installed: its HTTP library, OkHttp,
    refuses to run below Android 5, and ATL otherwise reports the app's
    minSdk, 19 for microG).
  - Broadcasts reach other apps: an intent aimed at another package goes to
    that app's "sendBroadcast" D-Bus action (D-Bus starts it if needed), and
    sendOrderedBroadcast() works (microG delivers Cloud Messaging with it).
  - WebView: addJavascriptInterface() works (a synchronous bridge through a
    custom URI scheme), javascript: URLs and evaluateJavascript() run,
    setUserAgentString() applies, getUrl() answers, and CookieManager reads
    and writes WebKit's cookies. microG's Google sign-in page needs all of it.
  - NENE_ATL_HIDDEN=1 starts an app without showing its window (microG
    running in the background for Cloud Messaging, or an app woken by a push
    message); D-Bus "activate" shows it later.
"""
import os
import sys

top = sys.argv[1]
done = []


def patch(rel, pairs, marker='NeneOS-gms'):
    p = os.path.join(top, rel)
    s = open(p).read()
    if marker in s:
        return
    for a, b in pairs:
        assert s.count(a) == 1, (rel, a[:70])
        s = s.replace(a, b, 1)
    open(p, 'w').write(s)
    done.append(rel)


# ------------------------------------------------------------------ SDK floor
patch('src/api-impl/android/os/Build.java', [(
"""			/* !!! forcing a RESOURCES_SDK_INT value different from SDK_INT can cause issues, including crashes */""",
"""			// NeneOS-gms: a floor (atl.sdk_int_min) unless SDK_INT is forced
			String SDK_INT_min_str = System.getProperty("atl.sdk_int_min");
			if (SDK_INT_str == null && SDK_INT_min_str != null) {
				try {
					SDK_INT_tmp = Math.max(SDK_INT_tmp, Integer.parseInt(SDK_INT_min_str));
				} catch (NumberFormatException e) {
				}
			}

			/* !!! forcing a RESOURCES_SDK_INT value different from SDK_INT can cause issues, including crashes */""")])

# ------------------------------------------------------------------ broadcasts
patch('src/api-impl/android/content/Context.java', [
("""	protected static native void nativeStartExternalService(Intent service);
""",
"""	protected static native void nativeStartExternalService(Intent service);
	// NeneOS-gms: the target app's "sendBroadcast" D-Bus action
	protected static native void nativeSendExternalBroadcast(Intent intent);

	/** The package an intent is explicitly aimed at, if it isn't this app. */
	private String externalTarget(Intent intent) {
		String pkg = intent.getPackage();
		if (pkg == null && intent.getComponent() != null)
			pkg = intent.getComponent().getPackageName();
		if (pkg == null)
			return null;
		ATLLoadedApp primary = ATLLoadedApp.getPrimaryApplication();
		if (primary != null && primary.pkg != null && pkg.equals(primary.pkg.packageName))
			return null;
		if ("android".equals(pkg) || "atl".equals(pkg))
			return null;
		return pkg;
	}
"""),
("""	@Export
	public void sendBroadcast(Intent intent) {
		if ("org.unifiedpush.android.distributor.REGISTER".equals(intent.getAction())) {""",
"""	@Export
	public void sendBroadcast(Intent intent) {
		String external = externalTarget(intent);
		if (external != null) {
			Intent copy = new Intent(intent);
			copy.setPackage(external);
			try {
				nativeSendExternalBroadcast(copy);
			} catch (Throwable e) {
				e.printStackTrace();
			}
			return;
		}
		if ("org.unifiedpush.android.distributor.REGISTER".equals(intent.getAction())) {"""),
("""	public void sendOrderedBroadcast(Intent intent, String receiverPermission, BroadcastReceiver resultReceiver, Handler handler, int flags, String extra, Bundle options) {
		System.out.println("sendOrderedBroadcast(" + intent + ", " + receiverPermission + ", " + resultReceiver + ", " + handler + ", " + flags + ", " + extra + ", " + options + ") called");
	}""",
"""	public void sendOrderedBroadcast(Intent intent, String receiverPermission) {
		sendBroadcast(intent);
	}

	public void sendOrderedBroadcast(final Intent intent, String receiverPermission, final BroadcastReceiver resultReceiver, Handler handler, int initialCode, String initialData, Bundle initialExtras) {
		sendBroadcast(intent);
		if (resultReceiver != null) {
			final Context context = this;
			(handler != null ? handler : new Handler(android.os.Looper.getMainLooper())).post(new Runnable() {
				@Override
				public void run() {
					resultReceiver.onReceive(context, intent);
				}
			});
		}
	}

	public void sendOrderedBroadcast(Intent intent, String receiverPermission, String receiverAppOp, BroadcastReceiver resultReceiver, Handler handler, int initialCode, String initialData, Bundle initialExtras) {
		sendOrderedBroadcast(intent, receiverPermission, resultReceiver, handler, initialCode, initialData, initialExtras);
	}

	public void sendOrderedBroadcastAsUser(Intent intent, android.os.UserHandle user, String receiverPermission, BroadcastReceiver resultReceiver, Handler handler, int initialCode, String initialData, Bundle initialExtras) {
		sendOrderedBroadcast(intent, receiverPermission, resultReceiver, handler, initialCode, initialData, initialExtras);
	}

	public void sendBroadcastAsUser(Intent intent, android.os.UserHandle user) {
		sendBroadcast(intent);
	}

	public void sendBroadcastAsUser(Intent intent, android.os.UserHandle user, String receiverPermission) {
		sendBroadcast(intent);
	}"""),
])

patch('src/api-impl-jni/content/android_content_Context.c', [(
"""JNIEXPORT void JNICALL Java_android_content_Context_nativeStartExternalService(JNIEnv *env, jclass this, jobject intent)""",
"""/* NeneOS-gms: deliver a broadcast to another app over its D-Bus actions */
JNIEXPORT void JNICALL Java_android_content_Context_nativeSendExternalBroadcast(JNIEnv *env, jclass this, jobject intent)
{
	GVariant *variant = intent_serialize(env, intent);
	jstring package_jstr = _GET_OBJ_FIELD(intent, "packageName", "Ljava/lang/String;");
	if (!package_jstr) {
		g_variant_unref(g_variant_ref_sink(variant));
		return;
	}
	const char *package = (*env)->GetStringUTFChars(env, package_jstr, NULL);
	char *object_path = g_strdup_printf("/%s", package);
	g_strdelimit(object_path, ".", '/');
	g_strdelimit(object_path, "-", '_');
	GDBusConnection *connection = g_bus_get_sync(G_BUS_TYPE_SESSION, NULL, NULL);
	if (connection) {
		GActionGroup *action_group = G_ACTION_GROUP(g_dbus_action_group_get(connection, package, object_path));
		g_action_group_activate_action(action_group, "sendBroadcast", variant);
		g_object_unref(action_group);
		g_object_unref(connection);
	} else {
		g_variant_unref(g_variant_ref_sink(variant));
	}
	g_free(object_path);
	(*env)->ReleaseStringUTFChars(env, package_jstr, package);
}

JNIEXPORT void JNICALL Java_android_content_Context_nativeStartExternalService(JNIEnv *env, jclass this, jobject intent)""")])

# ------------------------------------------------------------------ WebView
patch('src/api-impl/meson.build', [(
"""	'android/webkit/DownloadListener.java',""",
"""	'android/webkit/DownloadListener.java',
	'android/webkit/JavascriptInterface.java', # NeneOS-gms""")])

p = os.path.join(top, 'src/api-impl/android/webkit/JavascriptInterface.java')
if not os.path.exists(p):
    open(p, 'w').write("""package android.webkit;

import java.lang.annotation.ElementType;
import java.lang.annotation.Retention;
import java.lang.annotation.RetentionPolicy;
import java.lang.annotation.Target;

// NeneOS-gms: methods a page may call through addJavascriptInterface()
@Retention(RetentionPolicy.RUNTIME)
@Target({ElementType.METHOD})
public @interface JavascriptInterface {
}
""")
    done.append('JavascriptInterface.java')

patch('src/api-impl/android/webkit/ValueCallback.java', [(
"""public interface ValueCallback {}""",
"""// NeneOS-gms: Android's shape
public interface ValueCallback<T> {
	void onReceiveValue(T value);
}""")])

patch('src/api-impl/android/webkit/WebSettings.java', [
("""public class WebSettings {
""",
"""public class WebSettings {
	// NeneOS-gms: settings of one WebView (user agent)
	static final String DEFAULT_USER_AGENT = "Mozilla/5.0 (Linux; Android 13; NeneOS) AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 Chrome/120.0.0.0 Mobile Safari/537.36";
	private WebView webView;
	private String userAgent;

	public WebSettings() {}

	WebSettings(WebView webView) {
		this.webView = webView;
	}
"""),
("""	public static String getDefaultUserAgent(android.content.Context context) {
		return "GDPR VIOLATION";
	}

	public String getUserAgentString() {
		return "GDPR VIOLATION";
	}

	public void setUserAgentString(String userAgentString) {}""",
"""	public static String getDefaultUserAgent(android.content.Context context) {
		return DEFAULT_USER_AGENT;
	}

	public String getUserAgentString() {
		return userAgent != null ? userAgent : DEFAULT_USER_AGENT;
	}

	public void setUserAgentString(String userAgentString) {
		userAgent = userAgentString;
		if (webView != null)
			webView.internalSetUserAgent(getUserAgentString());
	}"""),
])

patch('src/api-impl/android/webkit/CookieManager.java', [
("""	public String getCookie(String url) {
		return "";
	}

	public void setCookie(String url, String value) {}""",
"""	// NeneOS-gms: WebKit's cookies
	public String getCookie(String url) {
		if (url == null)
			return null;
		String c = WebView.nativeGetCookie(url);
		return c == null || c.isEmpty() ? null : c;
	}

	public void setCookie(String url, String value) {
		if (url != null && value != null)
			WebView.nativeSetCookie(url, value);
	}

	public void setCookie(String url, String value, ValueCallback<Boolean> callback) {
		setCookie(url, value);
		if (callback != null)
			callback.onReceiveValue(Boolean.TRUE);
	}"""),
("""	public void removeAllCookies(ValueCallback callback) {}""",
"""	public void removeAllCookies(ValueCallback callback) {
		WebView.nativeClearCookies();
		if (callback != null)
			callback.onReceiveValue(Boolean.TRUE);
	}"""),
])

patch('src/api-impl/android/webkit/WebView.java', [
("""	private WebViewClient webViewClient;
""",
"""	private WebViewClient webViewClient;
	// NeneOS-gms
	private String currentUrl;
	private WebSettings settings;
	private static final java.util.ArrayList<Object> jsObjects = new java.util.ArrayList<>();
"""),
("""	public WebSettings getSettings() {
		return new WebSettings();
	}""",
"""	public WebSettings getSettings() {
		if (settings == null) {
			settings = new WebSettings(this);
			internalSetUserAgent(settings.getUserAgentString());
		}
		return settings;
	}

	void internalSetUserAgent(String ua) {
		if (widget != 0)
			native_setUserAgent(widget, ua);
	}

	public String getUrl() {
		return currentUrl;
	}

	public String getOriginalUrl() {
		return currentUrl;
	}

	public String getTitle() {
		return null;
	}

	// called by native code for a page's synchronous call to an object given to addJavascriptInterface()
	@Export
	static String internalJsCall(int id, String method, String args) {
		Object obj;
		synchronized (jsObjects) {
			if (id < 0 || id >= jsObjects.size())
				return "null";
			obj = jsObjects.get(id);
		}
		try {
			org.json.JSONArray a = new org.json.JSONArray(args == null || args.isEmpty() ? "[]" : args);
			for (java.lang.reflect.Method m : obj.getClass().getMethods()) {
				if (!m.getName().equals(method) || m.getParameterTypes().length != a.length())
					continue;
				Class<?>[] types = m.getParameterTypes();
				Object[] values = new Object[types.length];
				for (int i = 0; i < types.length; i++) {
					Object v = a.isNull(i) ? null : a.get(i);
					Class<?> t = types[i];
					if (t == String.class)
						values[i] = v == null ? null : String.valueOf(v);
					else if (t == int.class || t == Integer.class)
						values[i] = v == null ? 0 : (int)a.optDouble(i, 0);
					else if (t == long.class || t == Long.class)
						values[i] = v == null ? 0L : (long)a.optDouble(i, 0);
					else if (t == double.class || t == Double.class)
						values[i] = a.optDouble(i, 0);
					else if (t == float.class || t == Float.class)
						values[i] = (float)a.optDouble(i, 0);
					else if (t == boolean.class || t == Boolean.class)
						values[i] = a.optBoolean(i, false);
					else
						values[i] = v;
				}
				Object r = m.invoke(obj, values);
				if (m.getReturnType() == void.class || r == null)
					return "null";
				if (r instanceof String)
					return org.json.JSONObject.quote((String)r);
				if (r instanceof Number || r instanceof Boolean)
					return String.valueOf(r);
				return org.json.JSONObject.quote(String.valueOf(r));
			}
		} catch (Throwable e) {
			e.printStackTrace();
		}
		return "null";
	}"""),
("""	void internalLoadChanged(int loadState, String url) {
		if (loadState""",
"""	void internalLoadChanged(int loadState, String url) {
		currentUrl = url;
		if (loadState"""),
("""	public void addJavascriptInterface(Object object, String name) {""",
"""	public void addJavascriptInterface(Object object, String name) {
		// NeneOS-gms: methods marked @JavascriptInterface become window[name].method(...)
		if (widget != 0 && object != null && name != null) {
			java.util.LinkedHashSet<String> names = new java.util.LinkedHashSet<>();
			for (java.lang.reflect.Method m : object.getClass().getMethods()) {
				if (m.isAnnotationPresent(JavascriptInterface.class))
					names.add(m.getName());
			}
			int id;
			synchronized (jsObjects) {
				id = jsObjects.size();
				jsObjects.add(object);
			}
			native_addJavascriptInterface(widget, id, name, names.toArray(new String[0]));
		}"""),
("""		if (url.startsWith("javascript:")) {
			System.out.println("loadUrl: " + url + " - not implemented yet");
			return;
		}""",
"""		if (url.startsWith("javascript:")) {
			native_runJavaScript(widget, url.substring("javascript:".length()));
			return;
		}"""),
("""	public void evaluateJavascript(String script, ValueCallback resultCallback) {}""",
"""	public void evaluateJavascript(String script, ValueCallback resultCallback) {
		native_runJavaScript(widget, script);
		if (resultCallback != null)
			resultCallback.onReceiveValue(null);
	}"""),
("""	private native void native_loadUrl(long widget, String url);""",
"""	private native void native_loadUrl(long widget, String url);
	// NeneOS-gms
	private native void native_runJavaScript(long widget, String script);
	private native void native_setUserAgent(long widget, String ua);
	private native void native_addJavascriptInterface(long widget, int id, String name, String[] methods);
	static native String nativeGetCookie(String url);
	static native void nativeSetCookie(String url, String value);
	static native void nativeClearCookies();"""),
])

patch('src/api-impl-jni/widgets/android_webkit_WebView.c', [
("""static void asset_uri_scheme_request_cb(WebKitURISchemeRequest *request, gpointer user_data)""",
"""/* NeneOS-gms: a page calls Java synchronously: XMLHttpRequest (sync) to
 * atl-bridge://call/<object id>/<method>?<JSON array of arguments>, answered
 * here on the main thread with the JSON-encoded return value. */
static void bridge_uri_scheme_request_cb(WebKitURISchemeRequest *request, gpointer user_data)
{
	const gchar *uri = webkit_uri_scheme_request_get_uri(request);
	const gchar *path = webkit_uri_scheme_request_get_path(request);
	int id = -1;
	char method[128] = "";
	const char *result = "null";
	char *owned = NULL;
	if (path && sscanf(path, "/%d/%127[A-Za-z0-9_$]", &id, method) == 2) {
		const char *q = strchr(uri, '?');
		char *args = g_uri_unescape_string(q ? q + 1 : "", NULL);
		JNIEnv *env = get_jni_env();
		jstring r = J__WebView__internalJsCall(env, id, _JSTRING(method), _JSTRING(args ? args : "[]"));
		if ((*env)->ExceptionCheck(env))
			(*env)->ExceptionDescribe(env);
		if (r) {
			owned = g_strdup(_CSTRING(r));
			result = owned;
		}
		g_free(args);
	}
	gsize len = strlen(result);
	GInputStream *stream = g_memory_input_stream_new_from_data(g_strdup(result), len, g_free);
	WebKitURISchemeResponse *response = webkit_uri_scheme_response_new(stream, len);
	webkit_uri_scheme_response_set_content_type(response, "application/json");
	SoupMessageHeaders *headers = soup_message_headers_new(SOUP_MESSAGE_HEADERS_RESPONSE);
	soup_message_headers_append(headers, "Access-Control-Allow-Origin", "*");
	webkit_uri_scheme_response_set_http_headers(response, headers);
	webkit_uri_scheme_request_finish_with_response(request, response);
	g_object_unref(response);
	g_object_unref(stream);
	g_free(owned);
}

static void register_bridge_scheme(WebKitWebView *webview)
{
	static gboolean registered = FALSE;
	if (registered)
		return;
	registered = TRUE;
	WebKitWebContext *context = webkit_web_view_get_context(webview);
	webkit_web_context_register_uri_scheme(context, "atl-bridge", bridge_uri_scheme_request_cb, NULL, NULL);
	WebKitSecurityManager *security = webkit_web_context_get_security_manager(context);
	webkit_security_manager_register_uri_scheme_as_secure(security, "atl-bridge");
	webkit_security_manager_register_uri_scheme_as_cors_enabled(security, "atl-bridge");
}

static void asset_uri_scheme_request_cb(WebKitURISchemeRequest *request, gpointer user_data)"""),
("""	webkit_web_context_register_uri_scheme(webkit_web_view_get_context(WEBKIT_WEB_VIEW(webview)), "android-asset", asset_uri_scheme_request_cb, NULL, NULL);""",
"""	webkit_web_context_register_uri_scheme(webkit_web_view_get_context(WEBKIT_WEB_VIEW(webview)), "android-asset", asset_uri_scheme_request_cb, NULL, NULL);
	register_bridge_scheme(WEBKIT_WEB_VIEW(webview));"""),
])

p = os.path.join(top, 'src/api-impl-jni/widgets/android_webkit_WebView.c')
s = open(p).read()
if 'nativeGetCookie' not in s:
    s += r'''
/* ---------------------------------------------------------------- NeneOS-gms */

static WebKitWebView *as_web_view(jlong widget_ptr)
{
	if (!widget_ptr || !getenv("ATL_UGLY_ENABLE_WEBVIEW"))
		return NULL;
	GtkWidget *w = _PTR(widget_ptr);
	return WEBKIT_IS_WEB_VIEW(w) ? WEBKIT_WEB_VIEW(w) : NULL;
}

JNIEXPORT void JNICALL Java_android_webkit_WebView_native_1runJavaScript(JNIEnv *env, jobject this, jlong widget_ptr, jstring script)
{
	WebKitWebView *webview = as_web_view(widget_ptr);
	if (!webview || !script)
		return;
	webkit_web_view_evaluate_javascript(webview, _CSTRING(script), -1, NULL, NULL, NULL, NULL, NULL);
}

JNIEXPORT void JNICALL Java_android_webkit_WebView_native_1setUserAgent(JNIEnv *env, jobject this, jlong widget_ptr, jstring ua)
{
	WebKitWebView *webview = as_web_view(widget_ptr);
	if (!webview || !ua)
		return;
	webkit_settings_set_user_agent(webkit_web_view_get_settings(webview), _CSTRING(ua));
}

JNIEXPORT void JNICALL Java_android_webkit_WebView_native_1addJavascriptInterface(JNIEnv *env, jobject this, jlong widget_ptr, jint id, jstring name_jstr, jobjectArray methods)
{
	WebKitWebView *webview = as_web_view(widget_ptr);
	if (!webview || !name_jstr)
		return;
	const char *name = _CSTRING(name_jstr);
	GString *js = g_string_new("(function(){var c=function(m,a){var x=new XMLHttpRequest();");
	g_string_append_printf(js, "x.open('GET','atl-bridge://call/%d/'+m+'?'+encodeURIComponent(JSON.stringify(Array.prototype.slice.call(a))),false);", id);
	g_string_append(js, "try{x.send();return JSON.parse(x.responseText);}catch(e){return null;}};var o={};");
	jsize n = methods ? (*env)->GetArrayLength(env, methods) : 0;
	for (jsize i = 0; i < n; i++) {
		jstring m = (*env)->GetObjectArrayElement(env, methods, i);
		const char *ms = _CSTRING(m);
		if (ms && strspn(ms, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_$") == strlen(ms))
			g_string_append_printf(js, "o['%s']=function(){return c('%s',arguments);};", ms, ms);
		(*env)->DeleteLocalRef(env, m);
	}
	char *quoted = g_strescape(name, NULL);
	g_string_append_printf(js, "window['%s']=o;})();", quoted);
	g_free(quoted);
	WebKitUserContentManager *ucm = webkit_web_view_get_user_content_manager(webview);
	WebKitUserScript *script = webkit_user_script_new(js->str, WEBKIT_USER_CONTENT_INJECT_TOP_FRAME, WEBKIT_USER_SCRIPT_INJECT_AT_DOCUMENT_START, NULL, NULL);
	webkit_user_content_manager_add_script(ucm, script);
	webkit_user_script_unref(script);
	/* a page that is already loaded gets it too */
	webkit_web_view_evaluate_javascript(webview, js->str, -1, NULL, NULL, NULL, NULL, NULL);
	g_string_free(js, TRUE);
}

static WebKitCookieManager *cookie_manager(void)
{
	WebKitNetworkSession *session = webkit_network_session_get_default();
	return session ? webkit_network_session_get_cookie_manager(session) : NULL;
}

struct cookie_wait {
	gboolean done;
	GList *cookies;
};

static void got_cookies(GObject *source, GAsyncResult *res, gpointer data)
{
	struct cookie_wait *w = data;
	w->cookies = webkit_cookie_manager_get_cookies_finish(WEBKIT_COOKIE_MANAGER(source), res, NULL);
	w->done = TRUE;
}

JNIEXPORT jstring JNICALL Java_android_webkit_WebView_nativeGetCookie(JNIEnv *env, jclass klass, jstring url)
{
	WebKitCookieManager *cm = getenv("ATL_UGLY_ENABLE_WEBVIEW") ? cookie_manager() : NULL;
	if (!cm || !url)
		return NULL;
	struct cookie_wait w = {FALSE, NULL};
	webkit_cookie_manager_get_cookies(cm, _CSTRING(url), NULL, got_cookies, &w);
	gint64 deadline = g_get_monotonic_time() + 5 * G_USEC_PER_SEC;
	while (!w.done && g_get_monotonic_time() < deadline)
		g_main_context_iteration(NULL, TRUE);
	if (!w.done)
		return NULL; /* the callback may still come: w is on our stack, so leak-wait no further */
	GString *out = g_string_new("");
	for (GList *l = w.cookies; l; l = l->next) {
		SoupCookie *c = l->data;
		if (out->len)
			g_string_append(out, "; ");
		g_string_append_printf(out, "%s=%s", soup_cookie_get_name(c), soup_cookie_get_value(c));
		soup_cookie_free(c);
	}
	g_list_free(w.cookies);
	jstring r = _JSTRING(out->str);
	g_string_free(out, TRUE);
	return r;
}

JNIEXPORT void JNICALL Java_android_webkit_WebView_nativeSetCookie(JNIEnv *env, jclass klass, jstring url, jstring value)
{
	WebKitCookieManager *cm = getenv("ATL_UGLY_ENABLE_WEBVIEW") ? cookie_manager() : NULL;
	if (!cm || !url || !value)
		return;
	GUri *uri = g_uri_parse(_CSTRING(url), G_URI_FLAGS_NONE, NULL);
	if (!uri)
		return;
	SoupCookie *c = soup_cookie_parse(_CSTRING(value), uri);
	if (c) {
		webkit_cookie_manager_add_cookie(cm, c, NULL, NULL, NULL);
		soup_cookie_free(c);
	}
	g_uri_unref(uri);
}

JNIEXPORT void JNICALL Java_android_webkit_WebView_nativeClearCookies(JNIEnv *env, jclass klass)
{
	WebKitNetworkSession *session = getenv("ATL_UGLY_ENABLE_WEBVIEW") ? webkit_network_session_get_default() : NULL;
	if (!session)
		return;
	webkit_website_data_manager_clear(webkit_network_session_get_website_data_manager(session), WEBKIT_WEBSITE_DATA_COOKIES, 0, NULL, NULL, NULL);
}
'''
    open(p, 'w').write(s)

# ------------------------------------------------------------------ WebView, round 2
# microG's sign-in screen (LoginActivity) calls more of the Android WebView API
# than ATL had: a missing method aborts the whole app (NoSuchMethodError).
G2 = 'NeneOS-gms2'

patch('src/api-impl/meson.build', [(
"""	'android/webkit/WebResourceRequest.java',""",
"""	'android/webkit/SafeBrowsingResponse.java', # NeneOS-gms2
	'android/webkit/WebResourceError.java', # NeneOS-gms2
	'android/webkit/WebResourceRequest.java',""")], marker=G2)

for name, body in [
    ('WebResourceError.java', """package android.webkit;

// NeneOS-gms2
public abstract class WebResourceError {
	public abstract int getErrorCode();
	public abstract CharSequence getDescription();
}
"""),
    ('SafeBrowsingResponse.java', """package android.webkit;

// NeneOS-gms2
public abstract class SafeBrowsingResponse {
	public abstract void showInterstitial(boolean allowReporting);
	public abstract void proceed(boolean report);
	public abstract void backToSafety(boolean report);
}
"""),
]:
    p = os.path.join(top, 'src/api-impl/android/webkit', name)
    if not os.path.exists(p):
        open(p, 'w').write(body)
        done.append(name)

patch('src/api-impl/android/webkit/WebSettings.java', [(
"""	public static String getDefaultUserAgent(android.content.Context context) {""",
"""	// NeneOS-gms2: accepted, WebKitGTK has no equivalent
	private boolean safeBrowsing = true;
	private boolean offscreenPreRaster;
	private int forceDark = 1;
	private int disabledActionModeMenuItems;
	public void setNeedInitialFocus(boolean flag) {}
	public void setSafeBrowsingEnabled(boolean enabled) { safeBrowsing = enabled; }
	public boolean getSafeBrowsingEnabled() { return safeBrowsing; }
	public void setOffscreenPreRaster(boolean enabled) { offscreenPreRaster = enabled; }
	public boolean getOffscreenPreRaster() { return offscreenPreRaster; }
	public void setForceDark(int mode) { forceDark = mode; }
	public int getForceDark() { return forceDark; }
	public void setDisabledActionModeMenuItems(int menuItems) { disabledActionModeMenuItems = menuItems; }
	public int getDisabledActionModeMenuItems() { return disabledActionModeMenuItems; }

	public static String getDefaultUserAgent(android.content.Context context) {""")], marker=G2)

patch('src/api-impl/android/webkit/WebViewClient.java', [(
"""public class WebViewClient {
	public void onPageStarted(WebView view, String url) {}""",
"""public class WebViewClient {
	// NeneOS-gms2: ATL calls the two-argument form, apps override Android's
	public void onPageStarted(WebView view, String url) {
		onPageStarted(view, url, null);
	}
	public void onPageStarted(WebView view, String url, android.graphics.Bitmap favicon) {}
	public void onPageCommitVisible(WebView view, String url) {}
	public void onLoadResource(WebView view, String url) {}
	public void doUpdateVisitedHistory(WebView view, String url, boolean isReload) {}
	public void onReceivedError(WebView view, int errorCode, String description, String failingUrl) {}
	public void onReceivedError(WebView view, WebResourceRequest request, WebResourceError error) {}
	public void onReceivedHttpError(WebView view, WebResourceRequest request, WebResourceResponse errorResponse) {}
	public void onSafeBrowsingHit(WebView view, WebResourceRequest request, int threatType, SafeBrowsingResponse callback) {}
	public void onScaleChanged(WebView view, float oldScale, float newScale) {}""")], marker=G2)

patch('src/api-impl/android/webkit/WebView.java', [
("""	public void setWebChromeClient(WebChromeClient dummy) {}""",
"""	// NeneOS-gms2
	private WebChromeClient webChromeClient;

	public void setWebChromeClient(WebChromeClient client) {
		webChromeClient = client;
	}

	public WebChromeClient getWebChromeClient() {
		return webChromeClient;
	}

	public WebViewClient getWebViewClient() {
		return webViewClient;
	}

	public boolean canGoBack() {
		return widget != 0 && native_canGoBack(widget);
	}

	public void goBack() {
		if (widget != 0)
			native_goBack(widget);
	}

	public void reload() {
		if (widget != 0)
			native_reload(widget);
	}

	public void postUrl(String url, byte[] postData) {
		loadUrl(url);
	}

	private native boolean native_canGoBack(long widget);
	private native void native_goBack(long widget);
	private native void native_reload(long widget);
	private native void native_stopLoading(long widget);"""),
("""	public void stopLoading() {}""",
"""	public void stopLoading() {
		if (widget != 0)
			native_stopLoading(widget);
	}"""),
], marker=G2)

p = os.path.join(top, 'src/api-impl-jni/widgets/android_webkit_WebView.c')
s = open(p).read()
if G2 not in s:
    s += r'''
/* NeneOS-gms2: navigation */
JNIEXPORT jboolean JNICALL Java_android_webkit_WebView_native_1canGoBack(JNIEnv *env, jobject this, jlong widget_ptr)
{
	WebKitWebView *webview = as_web_view(widget_ptr);
	return webview && webkit_web_view_can_go_back(webview);
}

JNIEXPORT void JNICALL Java_android_webkit_WebView_native_1goBack(JNIEnv *env, jobject this, jlong widget_ptr)
{
	WebKitWebView *webview = as_web_view(widget_ptr);
	if (webview)
		webkit_web_view_go_back(webview);
}

JNIEXPORT void JNICALL Java_android_webkit_WebView_native_1reload(JNIEnv *env, jobject this, jlong widget_ptr)
{
	WebKitWebView *webview = as_web_view(widget_ptr);
	if (webview)
		webkit_web_view_reload(webview);
}

JNIEXPORT void JNICALL Java_android_webkit_WebView_native_1stopLoading(JNIEnv *env, jobject this, jlong widget_ptr)
{
	WebKitWebView *webview = as_web_view(widget_ptr);
	if (webview)
		webkit_web_view_stop_loading(webview);
}
'''
    open(p, 'w').write(s)
    done.append('android_webkit_WebView.c (gms2)')

# ------------------------------------------------------------------ hidden start
patch('src/main-executable/main.c', [
("""gboolean app_exit(GtkWindow *self, JNIEnv *env) // TODO: do more cleanup?
{
	activity_close_all();""",
"""gboolean app_exit(GtkWindow *self, JNIEnv *env) // TODO: do more cleanup?
{
	/* NeneOS-gms: a background service app (microG: push, accounts) keeps
	 * running with its window closed; "activate" shows it again */
	if (getenv("NENE_ATL_KEEP_RUNNING") && *getenv("NENE_ATL_KEEP_RUNNING") == '1') {
		gtk_widget_set_visible(GTK_WIDGET(self), FALSE);
		return TRUE;
	}
	activity_close_all();"""),
("""	gtk_widget_add_controller(window, GTK_EVENT_CONTROLLER(nene_click));
	gtk_window_present(GTK_WINDOW(window));""",
"""	gtk_widget_add_controller(window, GTK_EVENT_CONTROLLER(nene_click));
	/* NeneOS-gms: started in the background: no window until "activate" */
	if (getenv("NENE_ATL_HIDDEN") && *getenv("NENE_ATL_HIDDEN") == '1')
		unsetenv("NENE_ATL_HIDDEN");
	else
		gtk_window_present(GTK_WINDOW(window));"""),
])

print('patched:', ', '.join(done) if done else 'nothing (already patched)')
