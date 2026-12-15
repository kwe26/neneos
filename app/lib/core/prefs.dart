/// Per-account preferences.
class UserPrefs {
  // personalization
  bool darkMode = true;
  int accent = 0xFFFF8FB1;
  String wallpaper = 'nene'; // built-in id, or the path of the user's own picture
  String wallpaperFit = 'fill'; // fill | fit | stretch | center | tile
  bool transparency = true;
  String taskbarAlign = 'center'; // center | left
  bool taskbarLabels = false;
  bool taskbarAutoHide = false;
  bool desktopIcons = true;
  bool launcherShowRecent = true;
  bool windowShadows = true;
  bool roundedCorners = true;

  // time & language
  bool use24h = true;
  bool showSeconds = false;
  bool showDate = true;
  String dateFormat = 'yyyy-MM-dd';
  String firstDayOfWeek = 'Monday';
  String language = 'English (United States)';
  String region = 'Worldwide';

  // accessibility
  double textScale = 1.0;
  double uiScale = 0; // 0 = automatic
  bool highContrast = false;
  bool reduceMotion = false;
  double animationSpeed = 1.0;
  bool alwaysShowScrollbars = false;

  // display / sound / power (software-level where hardware control needs root)
  bool nightLight = false;
  double nightLightStrength = 0.45;
  double brightness = 1.0;
  double volume = 0.6;
  bool muted = false;
  bool systemSounds = true;
  int screenBlankMinutes = 0;

  // notifications
  bool notifications = true;
  bool dnd = false;
  bool notificationsOnLock = false;

  // input
  int keyRepeatDelay = 500;
  int keyRepeatRate = 30;
  double pointerSpeed = 2.0; // legacy (xset); libinput speeds below
  double mouseSpeed = 0.0;
  bool mouseAccel = true;
  bool mouseNatural = false;
  bool leftHanded = false;
  bool middleEmulation = false;
  bool touchpadEnabled = true;
  double touchpadSpeed = 0.0;
  bool tapToClick = true;
  bool tapDrag = true;
  bool touchpadNatural = true;
  bool twoFingerScroll = true;
  bool clickFinger = true;
  bool disableWhileTyping = true;
  bool volumeFeedback = true;

  // multitasking
  bool snapEnabled = true;
  bool snapAssist = true;
  bool snapLayoutsOnHover = true;
  bool snapEdgeDrag = true;

  // apps
  List<String> pinned = ['settings', 'files', 'browser', 'store', 'terminal', 'calculator'];
  List<String> recent = [];
  List<String> startupApps = [];
  bool calcScientific = false;
  double terminalFontSize = 14;
  String terminalTheme = 'nene';
  bool terminalCursorBlink = true;

  // files
  List<String> fileBookmarks = [];
  Map<String, String> openWith = {}; // extension -> app id ('editor', 'linux:mousepad', ...)
  bool filesShowHidden = false;
  bool filesGridView = false;
  String filesSort = 'name'; // name | size | modified | type
  bool filesSortDesc = false;
  bool filesFoldersFirst = true;
  bool filesConfirmTrash = false;
  bool filesSingleClick = false;
  bool editorWrap = true;
  double editorFontSize = 14;

  // developer
  bool performanceOverlay = false;
  bool showWindowIds = false;

  Map<String, dynamic> toJson() => {
        'darkMode': darkMode,
        'accent': accent,
        'wallpaper': wallpaper,
        'wallpaperFit': wallpaperFit,
        'transparency': transparency,
        'taskbarAlign': taskbarAlign,
        'taskbarLabels': taskbarLabels,
        'taskbarAutoHide': taskbarAutoHide,
        'desktopIcons': desktopIcons,
        'launcherShowRecent': launcherShowRecent,
        'windowShadows': windowShadows,
        'roundedCorners': roundedCorners,
        'use24h': use24h,
        'showSeconds': showSeconds,
        'showDate': showDate,
        'dateFormat': dateFormat,
        'firstDayOfWeek': firstDayOfWeek,
        'language': language,
        'region': region,
        'textScale': textScale,
        'uiScale': uiScale,
        'highContrast': highContrast,
        'reduceMotion': reduceMotion,
        'animationSpeed': animationSpeed,
        'alwaysShowScrollbars': alwaysShowScrollbars,
        'nightLight': nightLight,
        'nightLightStrength': nightLightStrength,
        'brightness': brightness,
        'volume': volume,
        'muted': muted,
        'systemSounds': systemSounds,
        'screenBlankMinutes': screenBlankMinutes,
        'notifications': notifications,
        'dnd': dnd,
        'notificationsOnLock': notificationsOnLock,
        'keyRepeatDelay': keyRepeatDelay,
        'keyRepeatRate': keyRepeatRate,
        'pointerSpeed': pointerSpeed,
        'mouseSpeed': mouseSpeed,
        'mouseAccel': mouseAccel,
        'mouseNatural': mouseNatural,
        'leftHanded': leftHanded,
        'middleEmulation': middleEmulation,
        'touchpadEnabled': touchpadEnabled,
        'touchpadSpeed': touchpadSpeed,
        'tapToClick': tapToClick,
        'tapDrag': tapDrag,
        'touchpadNatural': touchpadNatural,
        'twoFingerScroll': twoFingerScroll,
        'clickFinger': clickFinger,
        'disableWhileTyping': disableWhileTyping,
        'volumeFeedback': volumeFeedback,
        'snapEnabled': snapEnabled,
        'snapAssist': snapAssist,
        'snapLayoutsOnHover': snapLayoutsOnHover,
        'snapEdgeDrag': snapEdgeDrag,
        'pinned': pinned,
        'fileBookmarks': fileBookmarks,
        'openWith': openWith,
        'filesShowHidden': filesShowHidden,
        'filesGridView': filesGridView,
        'filesSort': filesSort,
        'filesSortDesc': filesSortDesc,
        'filesFoldersFirst': filesFoldersFirst,
        'filesConfirmTrash': filesConfirmTrash,
        'filesSingleClick': filesSingleClick,
        'editorWrap': editorWrap,
        'editorFontSize': editorFontSize,
        'recent': recent,
        'startupApps': startupApps,
        'calcScientific': calcScientific,
        'terminalFontSize': terminalFontSize,
        'terminalTheme': terminalTheme,
        'terminalCursorBlink': terminalCursorBlink,
        'performanceOverlay': performanceOverlay,
        'showWindowIds': showWindowIds,
      };

  static UserPrefs fromJson(Map<String, dynamic>? j) {
    final p = UserPrefs();
    if (j == null) return p;
    T v<T>(String k, T d) {
      final x = j[k];
      if (x is T) return x;
      if (d is double && x is num) return x.toDouble() as T;
      return d;
    }

    List<String> l(String k, List<String> d) =>
        j[k] is List ? (j[k] as List).map((e) => e.toString()).toList() : d;
    p
      ..darkMode = v('darkMode', p.darkMode)
      ..accent = v('accent', p.accent)
      ..wallpaper = v('wallpaper', p.wallpaper)
      ..wallpaperFit = v('wallpaperFit', p.wallpaperFit)
      ..transparency = v('transparency', p.transparency)
      ..taskbarAlign = v('taskbarAlign', p.taskbarAlign)
      ..taskbarLabels = v('taskbarLabels', p.taskbarLabels)
      ..taskbarAutoHide = v('taskbarAutoHide', p.taskbarAutoHide)
      ..desktopIcons = v('desktopIcons', p.desktopIcons)
      ..launcherShowRecent = v('launcherShowRecent', p.launcherShowRecent)
      ..windowShadows = v('windowShadows', p.windowShadows)
      ..roundedCorners = v('roundedCorners', p.roundedCorners)
      ..use24h = v('use24h', p.use24h)
      ..showSeconds = v('showSeconds', p.showSeconds)
      ..showDate = v('showDate', p.showDate)
      ..dateFormat = v('dateFormat', p.dateFormat)
      ..firstDayOfWeek = v('firstDayOfWeek', p.firstDayOfWeek)
      ..language = v('language', p.language)
      ..region = v('region', p.region)
      ..textScale = v('textScale', p.textScale)
      ..uiScale = v('uiScale', p.uiScale)
      ..highContrast = v('highContrast', p.highContrast)
      ..reduceMotion = v('reduceMotion', p.reduceMotion)
      ..animationSpeed = v('animationSpeed', p.animationSpeed)
      ..alwaysShowScrollbars = v('alwaysShowScrollbars', p.alwaysShowScrollbars)
      ..nightLight = v('nightLight', p.nightLight)
      ..nightLightStrength = v('nightLightStrength', p.nightLightStrength)
      ..brightness = v('brightness', p.brightness)
      ..volume = v('volume', p.volume)
      ..muted = v('muted', p.muted)
      ..systemSounds = v('systemSounds', p.systemSounds)
      ..screenBlankMinutes = v('screenBlankMinutes', p.screenBlankMinutes)
      ..notifications = v('notifications', p.notifications)
      ..dnd = v('dnd', p.dnd)
      ..notificationsOnLock = v('notificationsOnLock', p.notificationsOnLock)
      ..keyRepeatDelay = v('keyRepeatDelay', p.keyRepeatDelay)
      ..keyRepeatRate = v('keyRepeatRate', p.keyRepeatRate)
      ..pointerSpeed = v('pointerSpeed', p.pointerSpeed)
      ..mouseSpeed = v('mouseSpeed', p.mouseSpeed)
      ..mouseAccel = v('mouseAccel', p.mouseAccel)
      ..mouseNatural = v('mouseNatural', p.mouseNatural)
      ..leftHanded = v('leftHanded', p.leftHanded)
      ..middleEmulation = v('middleEmulation', p.middleEmulation)
      ..touchpadEnabled = v('touchpadEnabled', p.touchpadEnabled)
      ..touchpadSpeed = v('touchpadSpeed', p.touchpadSpeed)
      ..tapToClick = v('tapToClick', p.tapToClick)
      ..tapDrag = v('tapDrag', p.tapDrag)
      ..touchpadNatural = v('touchpadNatural', p.touchpadNatural)
      ..twoFingerScroll = v('twoFingerScroll', p.twoFingerScroll)
      ..clickFinger = v('clickFinger', p.clickFinger)
      ..disableWhileTyping = v('disableWhileTyping', p.disableWhileTyping)
      ..volumeFeedback = v('volumeFeedback', p.volumeFeedback)
      ..snapEnabled = v('snapEnabled', p.snapEnabled)
      ..snapAssist = v('snapAssist', p.snapAssist)
      ..snapLayoutsOnHover = v('snapLayoutsOnHover', p.snapLayoutsOnHover)
      ..snapEdgeDrag = v('snapEdgeDrag', p.snapEdgeDrag)
      ..pinned = l('pinned', p.pinned)
      ..fileBookmarks = l('fileBookmarks', p.fileBookmarks)
      ..openWith = (j['openWith'] is Map) ? Map<String, String>.from((j['openWith'] as Map).map((k, v) => MapEntry('$k', '$v'))) : {}
      ..filesShowHidden = v('filesShowHidden', p.filesShowHidden)
      ..filesGridView = v('filesGridView', p.filesGridView)
      ..filesSort = v('filesSort', p.filesSort)
      ..filesSortDesc = v('filesSortDesc', p.filesSortDesc)
      ..filesFoldersFirst = v('filesFoldersFirst', p.filesFoldersFirst)
      ..filesConfirmTrash = v('filesConfirmTrash', p.filesConfirmTrash)
      ..filesSingleClick = v('filesSingleClick', p.filesSingleClick)
      ..editorWrap = v('editorWrap', p.editorWrap)
      ..editorFontSize = v('editorFontSize', p.editorFontSize)
      ..recent = l('recent', p.recent)
      ..startupApps = l('startupApps', p.startupApps)
      ..calcScientific = v('calcScientific', p.calcScientific)
      ..terminalFontSize = v('terminalFontSize', p.terminalFontSize)
      ..terminalTheme = v('terminalTheme', p.terminalTheme)
      ..terminalCursorBlink = v('terminalCursorBlink', p.terminalCursorBlink)
      ..performanceOverlay = v('performanceOverlay', p.performanceOverlay)
      ..showWindowIds = v('showWindowIds', p.showWindowIds);
    return p;
  }
}

/// Machine-wide preferences.
class SystemPrefs {
  bool autoLoginGuest = true;
  bool guestEnabled = true;
  bool wipeGuestOnSignOut = true;
  bool lockRequiresPassword = true;
  bool showUserList = true;
  bool linuxApps = false;
  bool x11Snapshots = true;
  bool killLinuxAppsOnDisable = true;
  bool linuxAppsInLauncher = true;
  bool androidOnLogin = false;
  String deviceName = 'neneos';
  String? lastUserId;
  bool setupDone = false; // first-start setup (OOBE) finished
  bool wine = false; // Windows apps through Wine (needs linuxApps)
  bool wineTheme = true; // Wine's colours follow NeneOS
  String wineVersion = 'win10';
  String keyboardLayout = 'us'; // xkb layout[:variant]

  Map<String, dynamic> toJson() => {
        'autoLoginGuest': autoLoginGuest,
        'guestEnabled': guestEnabled,
        'wipeGuestOnSignOut': wipeGuestOnSignOut,
        'lockRequiresPassword': lockRequiresPassword,
        'showUserList': showUserList,
        'linuxApps': linuxApps,
        'x11Snapshots': x11Snapshots,
        'killLinuxAppsOnDisable': killLinuxAppsOnDisable,
        'linuxAppsInLauncher': linuxAppsInLauncher,
        'androidOnLogin': androidOnLogin,
        'deviceName': deviceName,
        'lastUserId': lastUserId,
        'setupDone': setupDone,
        'wine': wine,
        'wineTheme': wineTheme,
        'wineVersion': wineVersion,
        'keyboardLayout': keyboardLayout,
      };

  static SystemPrefs fromJson(Map<String, dynamic>? j) {
    final s = SystemPrefs();
    if (j == null) return s;
    T v<T>(String k, T d) => j[k] is T ? j[k] as T : d;
    s
      ..autoLoginGuest = v('autoLoginGuest', s.autoLoginGuest)
      ..guestEnabled = v('guestEnabled', s.guestEnabled)
      ..wipeGuestOnSignOut = v('wipeGuestOnSignOut', s.wipeGuestOnSignOut)
      ..lockRequiresPassword = v('lockRequiresPassword', s.lockRequiresPassword)
      ..showUserList = v('showUserList', s.showUserList)
      ..linuxApps = v('linuxApps', s.linuxApps)
      ..x11Snapshots = v('x11Snapshots', s.x11Snapshots)
      ..killLinuxAppsOnDisable = v('killLinuxAppsOnDisable', s.killLinuxAppsOnDisable)
      ..linuxAppsInLauncher = v('linuxAppsInLauncher', s.linuxAppsInLauncher)
      ..androidOnLogin = v('androidOnLogin', s.androidOnLogin)
      ..deviceName = v('deviceName', s.deviceName)
      ..setupDone = v('setupDone', s.setupDone)
      ..wine = v('wine', s.wine)
      ..wineTheme = v('wineTheme', s.wineTheme)
      ..wineVersion = v('wineVersion', s.wineVersion)
      ..keyboardLayout = v('keyboardLayout', s.keyboardLayout)
      ..lastUserId = j['lastUserId'] as String?;
    return s;
  }
}
