import 'dart:async';

import 'package:flutter/foundation.dart';

import 'database_service.dart';
import 'matrix_gateway.dart';
import 'sso_redirect_helper.dart';

/// Account data event type persisting cross-device user UI preferences.
const String userSettingsAccountDataType = 'org.carpool.user_settings';

/// Manages Matrix authentication, homeserver discovery, session restoration,
/// `org.carpool.user_settings` account data, and full logout data purging.
class MatrixSessionService extends ChangeNotifier {
  final MatrixGateway gateway;
  final DatabaseService dbService;
  final SsoRedirectHelper ssoRedirectHelper;
  final String _defaultHomeserver;

  bool _isLoggedIn = false;
  String _userId = '';
  String _homeserver;
  String _deviceId = '';
  String _themeMode = 'light'; // 'light' | 'dark'
  String _notificationSound = 'Default'; // 'Default' | 'Chime' | 'Mute'
  SyncStatus _syncStatus;

  /// Optional hook invoked after [logout] purges local storage and resets
  /// session state so sibling services can clear in-memory caches and timers.
  FutureOr<void> Function()? onLoggedOut;

  StreamSubscription<SyncStatus>? _syncStatusSubscription;

  bool get isLoggedIn => _isLoggedIn;
  String get userId => _userId;
  String get homeserver => _homeserver;
  String get deviceId => _deviceId;
  String get themeMode => _themeMode;
  String get notificationSound => _notificationSound;
  SyncStatus get syncStatus => _syncStatus;

  MatrixSessionService({
    required this.gateway,
    required this.dbService,
    required this.ssoRedirectHelper,
    String defaultHomeserver = 'https://matrix.org',
    this.onLoggedOut,
  })  : _defaultHomeserver = _cleanUrl(defaultHomeserver),
        _homeserver = _cleanUrl(defaultHomeserver),
        _syncStatus = gateway.syncStatus {
    _syncStatusSubscription = gateway.syncStatusStream.listen((status) {
      if (_syncStatus == status) return;
      _syncStatus = status;
      notifyListeners();
    });
  }

  @override
  void dispose() {
    _syncStatusSubscription?.cancel();
    super.dispose();
  }

  static String _cleanUrl(String url) {
    var cleaned = url.trim();
    if (!cleaned.startsWith('http://') && !cleaned.startsWith('https://')) {
      cleaned = 'https://$cleaned';
    }
    while (cleaned.endsWith('/')) {
      cleaned = cleaned.substring(0, cleaned.length - 1);
    }
    return cleaned;
  }

  /// Extracts the homeserver domain (preserving `:port` when present) from a
  /// Matrix user ID (`@alice:example.org:8448`), URL, `host:port`, `user:host`,
  /// or bare domain. Returns `null` for blank strings or bare usernames.
  String? parseHomeserverDomain(String input) {
    final trimmed = input.trim();
    if (trimmed.isEmpty) return null;

    if (trimmed.startsWith('@') && trimmed.contains(':')) {
      final colonIndex = trimmed.indexOf(':');
      final domain = trimmed.substring(colonIndex + 1).trim();
      return domain.isEmpty ? null : domain;
    } else if (trimmed.startsWith('http://') ||
        trimmed.startsWith('https://')) {
      final uri = Uri.tryParse(trimmed);
      if (uri == null || uri.host.isEmpty) return null;
      return uri.hasPort ? '${uri.host}:${uri.port}' : uri.host;
    } else if (trimmed.contains(':') && !trimmed.contains('/')) {
      final parts = trimmed.split(':');
      if (parts.length == 2 && int.tryParse(parts[1]) == null) {
        final domain = parts[1].trim();
        return domain.isEmpty ? null : domain;
      }
      return trimmed;
    } else if (trimmed.contains('.')) {
      var domain = trimmed;
      while (domain.endsWith('/')) {
        domain = domain.substring(0, domain.length - 1);
      }
      domain = domain.trim();
      return domain.isEmpty ? null : domain;
    }
    return null;
  }

  Future<String> discoverHomeserver(String domainOrUrl) {
    return gateway.discoverHomeserver(domainOrUrl);
  }

  Future<Map<String, dynamic>> getLoginFlows({String? homeserverUrl}) {
    final target = homeserverUrl != null && homeserverUrl.trim().isNotEmpty
        ? homeserverUrl.trim()
        : _homeserver;
    return gateway.getLoginFlows(homeserverUrl: target);
  }

  String getSsoRedirectUrl({
    String? homeserverUrl,
    String? idpId,
  }) {
    final hs = homeserverUrl != null && homeserverUrl.trim().isNotEmpty
        ? _cleanUrl(homeserverUrl)
        : _homeserver;
    final encodedRedirect =
        Uri.encodeComponent(ssoRedirectHelper.buildRedirectUrl());
    if (idpId != null && idpId.isNotEmpty) {
      return '$hs/_matrix/client/v3/login/sso/redirect/${Uri.encodeComponent(idpId)}'
          '?redirectUrl=$encodedRedirect';
    }
    return '$hs/_matrix/client/v3/login/sso/redirect'
        '?redirectUrl=$encodedRedirect';
  }

  Future<void> loadSession() async {
    final session = await gateway.restoreSession();
    _syncStatus = gateway.syncStatus;

    if (session != null) {
      _applySession(session);
      await _loadUserPreferencesFromLocal();
      await _fetchUserPreferences();
    } else {
      _resetState();
      await _loadUserPreferencesFromLocal();
    }
    notifyListeners();
  }

  Future<void> login(
    String username,
    String password, {
    String? homeserverUrl,
    String? initialDeviceDisplayName,
  }) async {
    final targetHomeserver =
        homeserverUrl != null && homeserverUrl.trim().isNotEmpty
            ? homeserverUrl.trim()
            : _homeserver;
    final session = await gateway.loginPassword(
      username: username,
      password: password,
      homeserverUrl: targetHomeserver,
      initialDeviceDisplayName: initialDeviceDisplayName,
    );
    _applySession(session);
    _syncStatus = gateway.syncStatus;
    await _fetchUserPreferences();
    notifyListeners();
  }

  Future<void> loginWithToken(
    String token, {
    String? homeserverUrl,
    String? initialDeviceDisplayName,
  }) async {
    final targetHomeserver =
        homeserverUrl != null && homeserverUrl.trim().isNotEmpty
            ? homeserverUrl.trim()
            : _homeserver;
    final session = await gateway.loginToken(
      token: token,
      homeserverUrl: targetHomeserver,
      initialDeviceDisplayName: initialDeviceDisplayName,
    );
    _applySession(session);
    _syncStatus = gateway.syncStatus;
    await _fetchUserPreferences();
    notifyListeners();
  }

  Future<void> saveUserPreferences({
    String? themeMode,
    String? notificationSound,
  }) async {
    if (themeMode == 'light' || themeMode == 'dark') {
      _themeMode = themeMode!;
      await dbService.setSetting('theme_mode', _themeMode);
    }
    if (notificationSound != null && notificationSound.isNotEmpty) {
      _notificationSound = notificationSound;
      await dbService.setSetting('notification_sound', _notificationSound);
    }
    notifyListeners();

    if (!_isLoggedIn) return;
    await gateway.setAccountData(userSettingsAccountDataType, {
      'theme_mode': _themeMode,
      'notification_sound': _notificationSound,
    });
  }

  Future<void> logout() async {
    try {
      await gateway.logout();
    } finally {
      await dbService.purgeAllData();
      _resetState();
      _syncStatus = gateway.syncStatus;
      await onLoggedOut?.call();
      notifyListeners();
    }
  }

  void _applySession(GatewayAuthSession session) {
    _isLoggedIn = session.userId.isNotEmpty;
    _userId = session.userId;
    _homeserver = session.homeserver.isNotEmpty
        ? _cleanUrl(session.homeserver)
        : _defaultHomeserver;
    _deviceId = session.deviceId;
  }

  void _resetState() {
    _isLoggedIn = false;
    _userId = '';
    _homeserver = _defaultHomeserver;
    _deviceId = '';
    _themeMode = 'light';
    _notificationSound = 'Default';
  }

  Future<void> _loadUserPreferencesFromLocal() async {
    final storedTheme = await dbService.getSetting('theme_mode');
    if (storedTheme == 'light' || storedTheme == 'dark') {
      _themeMode = storedTheme!;
    }
    final storedSound = await dbService.getSetting('notification_sound');
    if (storedSound != null && storedSound.isNotEmpty) {
      _notificationSound = storedSound;
    }
  }

  Future<void> _fetchUserPreferences() async {
    try {
      final data = await gateway.getAccountData(userSettingsAccountDataType);
      if (data == null) return;
      final remoteTheme = data['theme_mode'] as String?;
      final remoteSound = data['notification_sound'] as String?;
      if (remoteTheme == 'light' || remoteTheme == 'dark') {
        _themeMode = remoteTheme!;
        await dbService.setSetting('theme_mode', _themeMode);
      }
      if (remoteSound != null && remoteSound.isNotEmpty) {
        _notificationSound = remoteSound;
        await dbService.setSetting('notification_sound', _notificationSound);
      }
    } catch (e) {
      debugPrint('Error fetching user preferences from account data: $e');
    }
  }
}
