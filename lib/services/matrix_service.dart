import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:cryptography/cryptography.dart';
import 'matrix_ssss.dart';

import 'package:shared_preferences/shared_preferences.dart';

import 'database_service.dart';
import 'matrix_device_keys.dart';
import 'matrix_rust_sdk_binding.dart';
import '../models/models.dart';

class MatrixService extends ChangeNotifier {
  MatrixRustSdkBinding? _rustSdkBinding;

  MatrixRustSdkBinding? get rustSdkBinding => _rustSdkBinding;
  final DatabaseService dbService;
  final http.Client _client;
  final DeviceKeyStore _deviceKeyStore;
  MatrixDeviceKeys? _deviceKeys;

  bool _isLoggedIn = false;
  String _username = '';
  String _homeserver = 'https://matrix.org';
  String _accessToken = '';
  String _deviceId = '';
  String _syncToken = '';
  bool _isOffline = false;
  bool _isCurrentDeviceVerified = false;
  String _currentDeviceFingerprint = '';
  String _themeMode = 'light'; // 'light' | 'dark'
  String _notificationSound = 'Default'; // 'Default' | 'Chime' | 'Mute'

  List<MatrixDevice> _devices = [];

  bool get isLoggedIn => _isLoggedIn;
  String get username => _username;
  String get homeserver => _homeserver;
  String get accessToken => _accessToken;
  String get deviceId => _deviceId;
  String get syncToken => _syncToken;
  bool get isOffline => _isOffline;
  bool get isCurrentDeviceVerified => _isCurrentDeviceVerified;
  String get currentDeviceFingerprint => _currentDeviceFingerprint;
  String get themeMode => _themeMode;
  String get notificationSound => _notificationSound;
  MatrixDeviceKeys? get deviceKeys => _deviceKeys;
  List<MatrixDevice> get devices => List.unmodifiable(_devices);

  MatrixService({
    required this.dbService,
    http.Client? client,
    DeviceKeyStore? deviceKeyStore,
  })  : _client = client ?? http.Client(),
        _deviceKeyStore = deviceKeyStore ?? FlutterSecureDeviceKeyStore();

  static int _idSequence = 0;

  /// Generates a unique ID using microsecond timestamp and a monotonic sequence.
  String _nextUniqueId(String prefix, {String suffix = ''}) {
    final ts = DateTime.now().microsecondsSinceEpoch;
    final seq = _idSequence++;
    return '$prefix${ts}_$seq$suffix';
  }

  String _cleanUrl(String url) {
    var cleaned = url.trim();
    if (!cleaned.startsWith('http://') && !cleaned.startsWith('https://')) {
      cleaned = 'https://$cleaned';
    }
    if (cleaned.endsWith('/')) {
      cleaned = cleaned.substring(0, cleaned.length - 1);
    }
    return cleaned;
  }

  /// Resolves the canonical homeserver base URL via `/.well-known/matrix/client`.
  /// Falls back to the sanitized domain if .well-known resolution fails.
  Future<String> discoverHomeserver(String domainOrUrl) async {
    final cleaned = _cleanUrl(domainOrUrl);
    final uri = Uri.parse(cleaned);
    final wellKnownUri = Uri.parse('${uri.scheme}://${uri.host}${uri.hasPort ? ':${uri.port}' : ''}/.well-known/matrix/client');

    try {
      final response = await _client.get(wellKnownUri).timeout(const Duration(seconds: 5));
      if (response.statusCode == 200) {
        final data = jsonDecode(response.body) as Map<String, dynamic>;
        final baseUrl = data['m.homeserver']?['base_url'] as String?;
        if (baseUrl != null && baseUrl.isNotEmpty) {
          return _cleanUrl(baseUrl);
        }
      }
    } catch (e) {
      debugPrint('Well-known discovery failed for $cleaned: $e. Using fallback URL.');
    }
    return cleaned;
  }

  /// Resolves homeserver domain or URL via well-known lookup.
  Future<String> resolveHomeserver(String domainOrUrl) => discoverHomeserver(domainOrUrl);

  /// Pure parser extracting the domain (and optional port) from a Matrix user ID,
  /// URL, host:port string, or bare domain.
  ///
  /// Returns null for bare usernames (e.g. 'alice') or empty strings.
  String? parseHomeserverDomain(String userIdOrHomeserver) {
    final trimmed = userIdOrHomeserver.trim();
    if (trimmed.isEmpty) return null;

    if (trimmed.startsWith('@') && trimmed.contains(':')) {
      final colonIndex = trimmed.indexOf(':');
      final domain = trimmed.substring(colonIndex + 1).trim();
      return domain.isEmpty ? null : domain;
    } else if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      final uri = Uri.tryParse(trimmed);
      if (uri == null || uri.host.isEmpty) return null;
      return uri.hasPort ? '${uri.host}:${uri.port}' : uri.host;
    } else if (trimmed.contains(':') && !trimmed.contains('/')) {
      final parts = trimmed.split(':');
      if (parts.length == 2 && int.tryParse(parts[1]) == null) {
        final domain = parts[1].trim();
        return domain.isEmpty ? null : domain;
      } else {
        return trimmed;
      }
    } else if (trimmed.contains('.')) {
      var domain = trimmed;
      while (domain.endsWith('/')) {
        domain = domain.substring(0, domain.length - 1);
      }
      domain = domain.trim();
      return domain.isEmpty ? null : domain;
    } else {
      return null;
    }
  }

  /// Extracts the homeserver domain or host:port from a Matrix user ID (e.g. `@alice:matrix.org` -> `matrix.org`),
  /// and resolves it via `resolveHomeserver`.
  Future<String> parseHomeserverFromUserId(String userIdOrHomeserver) async {
    final trimmed = userIdOrHomeserver.trim();
    if (trimmed.isEmpty) return _homeserver;
    final domain = parseHomeserverDomain(trimmed) ?? trimmed;
    if (domain.isEmpty) return _homeserver;
    return await resolveHomeserver(domain);
  }

  Future<void> loadSession() async {
    final prefs = await SharedPreferences.getInstance();
    _accessToken = prefs.getString('matrix_access_token') ?? '';
    _username = prefs.getString('matrix_username') ?? '';
    _homeserver = prefs.getString('matrix_homeserver') ?? 'https://matrix.org';
    _deviceId = prefs.getString('matrix_device_id') ?? '';
    _syncToken = prefs.getString('matrix_sync_token') ?? '';
    _isLoggedIn = _accessToken.isNotEmpty && _username.isNotEmpty;

    if (_isLoggedIn && _deviceId.isNotEmpty) {
      _isCurrentDeviceVerified = (prefs.getString('matrix_device_status_$_deviceId') == 'Verified');
    } else {
      _isCurrentDeviceVerified = false;
    }

    await _loadUserPreferencesFromLocal();

    if (_isLoggedIn && !_isOffline) {
      unawaited(fetchUserPreferences());
      unawaited(fetchFamilyProfile());
      unawaited(fetchDevices());
      unawaited(syncJoinedRooms());
    }
    notifyListeners();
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

  /// Fetches per-user preferences (`theme_mode`, `notification_sound`) from Matrix
  /// account data (`org.carpool.user_settings`) and caches them locally.
  Future<void> fetchUserPreferences() async {
    if (_isOffline || !_isLoggedIn) {
      await _loadUserPreferencesFromLocal();
      notifyListeners();
      return;
    }

    try {
      final encodedUser = Uri.encodeComponent(_username);
      final uri = Uri.parse('$_homeserver/_matrix/client/v3/user/$encodedUser/account_data/org.carpool.user_settings');
      final response = await _client.get(
        uri,
        headers: {'Authorization': 'Bearer $_accessToken'},
      );
      if (response.statusCode == 200) {
        final data = jsonDecode(response.body) as Map<String, dynamic>;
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
        notifyListeners();
      }
    } catch (e) {
      debugPrint('Error fetching user preferences from Matrix account data: $e');
    }
  }

  /// Saves per-user preferences to local cache and Matrix account data
  /// (`org.carpool.user_settings`) so settings follow the user across devices.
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

    if (_isOffline || !_isLoggedIn) return;

    try {
      final encodedUser = Uri.encodeComponent(_username);
      final uri = Uri.parse('$_homeserver/_matrix/client/v3/user/$encodedUser/account_data/org.carpool.user_settings');
      await _client.put(
        uri,
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $_accessToken',
        },
        body: jsonEncode({
          'theme_mode': _themeMode,
          'notification_sound': _notificationSound,
        }),
      );
    } catch (e) {
      debugPrint('Error saving user preferences to Matrix account data: $e');
    }
  }

  /// Restores a family profile and its members from an `org.carpool.family.profile` payload.
  Future<void> _ingestFamilyProfile(String familyMatrixId, Map<String, dynamic> content) async {
    if (familyMatrixId.isEmpty) return;

    final homeLocation = content['home_location'] as Map<String, dynamic>? ?? {};
    final lat = (homeLocation['latitude'] as num?)?.toDouble() ??
        (content['latitude'] as num?)?.toDouble() ??
        0.0;
    final lng = (homeLocation['longitude'] as num?)?.toDouble() ??
        (content['longitude'] as num?)?.toDouble() ??
        0.0;
    final addressText = homeLocation['address_text'] as String? ??
        content['address_text'] as String? ??
        '';
    final familyName = content['family_name'] as String? ?? 'My Family';
    final lastUpdated = content['last_updated'] as int? ?? DateTime.now().millisecondsSinceEpoch;

    await dbService.insertFamily(Family(
      matrixId: familyMatrixId,
      familyName: familyName,
      latitude: lat,
      longitude: lng,
      addressText: addressText,
      lastUpdated: lastUpdated,
    ));

    final rawMembers = content['members'] as List<dynamic>? ?? [];
    for (final item in rawMembers) {
      if (item is! Map<String, dynamic>) continue;
      final memberId = (item['member_id'] ?? item['id']) as String?;
      if (memberId == null || memberId.isEmpty) continue;
      final memberMap = <String, dynamic>{
        ...item,
        'member_id': memberId,
        'matrix_id': familyMatrixId,
        'name': item['name'] as String? ?? item['member_name'] as String? ?? '',
        'member_matrix_id': item['member_matrix_id'] as String? ?? item['matrix_id'] as String? ?? '',
      };
      await dbService.insertFamilyMember(FamilyMember.fromMap(memberMap));
    }
  }

  /// Fetches the signed-in user's household profile from Matrix account data
  /// (`org.carpool.family.profile`) and restores it into local SQLite.
  Future<void> fetchFamilyProfile() async {
    if (_isOffline || !_isLoggedIn) return;

    try {
      final encodedUser = Uri.encodeComponent(_username);
      final uri = Uri.parse('$_homeserver/_matrix/client/v3/user/$encodedUser/account_data/org.carpool.family.profile');
      final response = await _client.get(
        uri,
        headers: {'Authorization': 'Bearer $_accessToken'},
      );
      if (response.statusCode == 200) {
        final content = jsonDecode(response.body) as Map<String, dynamic>;
        await _ingestFamilyProfile(_username, content);
        notifyListeners();
      }
    } catch (e) {
      debugPrint('Error fetching family profile from Matrix account data: $e');
    }
  }

  /// Persists the household profile and members locally and backs them up to
  /// Matrix account data (`org.carpool.family.profile`) so logout purge is lossless.
  Future<void> saveFamilyProfile(Family family, List<FamilyMember> members) async {
    await dbService.insertFamily(family);
    for (final m in members) {
      await dbService.insertFamilyMember(m);
    }
    notifyListeners();

    if (_isOffline || !_isLoggedIn) return;

    try {
      final encodedUser = Uri.encodeComponent(_username);
      final uri = Uri.parse('$_homeserver/_matrix/client/v3/user/$encodedUser/account_data/org.carpool.family.profile');
      await _client.put(
        uri,
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $_accessToken',
        },
        body: jsonEncode({
          'family_name': family.familyName,
          'last_updated': family.lastUpdated,
          'home_location': {
            'latitude': family.latitude,
            'longitude': family.longitude,
            'address_text': family.addressText,
          },
          'members': members.map((m) => m.toMap()).toList(),
        }),
      );
    } catch (e) {
      debugPrint('Error saving family profile to Matrix account data: $e');
    }
  }

  /// Publishes this family's organization participant assignments as a room state event
  /// (`org.carpool.org_participants`, state_key = current Matrix user ID).
  Future<void> publishOrgParticipants(String orgId, List<OrganizationParticipant> participants) async {
    if (_isOffline || !_isLoggedIn) return;

    try {
      final encodedUser = Uri.encodeComponent(_username);
      final uri = Uri.parse('$_homeserver/_matrix/client/v3/rooms/$orgId/state/org.carpool.org_participants/$encodedUser');
      await _client.put(
        uri,
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $_accessToken',
        },
        body: jsonEncode({
          'participants': participants.map((p) => p.toMap()).toList(),
        }),
      );
    } catch (e) {
      debugPrint('Error publishing organization participants: $e');
    }
  }

  Future<void> login(
    String username,
    String password, {
    String? homeserverUrl,
    String? initialDeviceDisplayName,
  }) async {
    if (homeserverUrl != null && homeserverUrl.isNotEmpty) {
      _homeserver = await discoverHomeserver(homeserverUrl);
    } else {
      _homeserver = await discoverHomeserver(_homeserver);
    }

    final rawUser = username.trim();
    final userIdentifier = rawUser.startsWith('@')
        ? rawUser.split(':').first.substring(1)
        : rawUser;

    final deviceName = initialDeviceDisplayName?.trim().isNotEmpty == true
        ? initialDeviceDisplayName!.trim()
        : 'Carpool Coordinator App';

    if (_isOffline) {
      _username = rawUser.startsWith('@') ? rawUser : '@$rawUser:${Uri.parse(_homeserver).host}';
      _accessToken = _nextUniqueId('syt_${_username}_offline_token_');
      _deviceId = 'OFFLINE_DEVICE_1';
      _isLoggedIn = true;
    } else {
      final loginUri = Uri.parse('$_homeserver/_matrix/client/v3/login');
      final response = await _client.post(
        loginUri,
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'type': 'm.login.password',
          'identifier': {
            'type': 'm.id.user',
            'user': userIdentifier,
          },
          'password': password,
          'initial_device_display_name': deviceName,
        }),
      );

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        _accessToken = data['access_token'] as String;
        _username = data['user_id'] as String;
        _deviceId = data['device_id'] as String? ?? _nextUniqueId('DEVICE_');
        _isLoggedIn = true;
      } else {
        final errJson = jsonDecode(response.body);
        final errMsg = errJson['error'] ?? 'Matrix login failed (${response.statusCode})';
        throw Exception(errMsg);
      }
    }

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('matrix_access_token', _accessToken);
    await prefs.setString('matrix_username', _username);
    await prefs.setString('matrix_homeserver', _homeserver);
    await prefs.setString('matrix_device_id', _deviceId);

    _rustSdkBinding = MatrixRustSdkBinding(
      homeserver: _homeserver,
      userId: _username,
      deviceId: _deviceId,
    );
    await _rustSdkBinding?.initializeSession();

    await uploadKeys();
    await fetchUserPreferences();
    await fetchFamilyProfile();
    await fetchDevices();
    await syncJoinedRooms();

    notifyListeners();
  }

  Future<Map<String, dynamic>> getLoginFlows({String? homeserverUrl}) async {
    final hs = homeserverUrl != null && homeserverUrl.isNotEmpty
        ? await discoverHomeserver(homeserverUrl)
        : await discoverHomeserver(_homeserver);

    try {
      final uri = Uri.parse('$hs/_matrix/client/v3/login');
      final response = await _client.get(uri);
      if (response.statusCode == 200) {
        return jsonDecode(response.body) as Map<String, dynamic>;
      }
    } catch (e) {
      debugPrint('Error querying login flows: $e');
    }
    return {'flows': []};
  }

  String getSsoRedirectUrl({
    String? homeserverUrl,
    String redirectUrl = 'https://matrix.org',
    String? idpId,
  }) {
    final hs = homeserverUrl != null && homeserverUrl.isNotEmpty
        ? _cleanUrl(homeserverUrl)
        : _homeserver;
    final encodedRedirect = Uri.encodeComponent(redirectUrl);
    if (idpId != null && idpId.isNotEmpty) {
      return '$hs/_matrix/client/v3/login/sso/redirect/$idpId?redirectUrl=$encodedRedirect';
    }
    return '$hs/_matrix/client/v3/login/sso/redirect?redirectUrl=$encodedRedirect';
  }

  Future<void> loginWithToken(
    String token, {
    String? homeserverUrl,
    String? initialDeviceDisplayName,
  }) async {
    if (homeserverUrl != null && homeserverUrl.isNotEmpty) {
      _homeserver = await discoverHomeserver(homeserverUrl);
    } else {
      _homeserver = await discoverHomeserver(_homeserver);
    }

    final deviceName = initialDeviceDisplayName?.trim().isNotEmpty == true
        ? initialDeviceDisplayName!.trim()
        : 'Carpool Coordinator App';

    if (_isOffline) {
      _username = '@sso_user:${Uri.parse(_homeserver).host}';
      _accessToken = _nextUniqueId('syt_${_username}_sso_token_');
      _deviceId = 'OFFLINE_DEVICE_SSO';
      _isLoggedIn = true;
    } else {
      final loginUri = Uri.parse('$_homeserver/_matrix/client/v3/login');
      final response = await _client.post(
        loginUri,
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'type': 'm.login.token',
          'token': token.trim(),
          'initial_device_display_name': deviceName,
        }),
      );

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        _accessToken = data['access_token'] as String;
        _username = data['user_id'] as String;
        _deviceId = data['device_id'] as String? ?? _nextUniqueId('DEVICE_');
        _isLoggedIn = true;
      } else {
        final errJson = jsonDecode(response.body);
        final errMsg = errJson['error'] ?? 'Matrix SSO token login failed (${response.statusCode})';
        throw Exception(errMsg);
      }
    }

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('matrix_access_token', _accessToken);
    await prefs.setString('matrix_username', _username);
    await prefs.setString('matrix_homeserver', _homeserver);
    await prefs.setString('matrix_device_id', _deviceId);

    await uploadKeys();
    await fetchUserPreferences();
    await fetchFamilyProfile();
    await fetchDevices();
    await syncJoinedRooms();

    notifyListeners();
  }

  // --- Device Management & Verification ---

  /// Formats an Ed25519 public key or fingerprint into standard 4-character blocks.
  String formatFingerprint(String ed25519Key) {
    final cleaned = ed25519Key.replaceAll(RegExp(r'[^A-Za-z0-9+/]'), '');
    if (cleaned.isEmpty) return '';
    final chunks = <String>[];
    for (int i = 0; i < cleaned.length; i += 4) {
      final end = (i + 4 < cleaned.length) ? i + 4 : cleaned.length;
      chunks.add(cleaned.substring(i, end));
    }
    return chunks.join(' ');
  }

  Future<void> fetchDevices() async {
    final prefs = await SharedPreferences.getInstance();

    if (_isOffline || !_isLoggedIn) {
      final devId = _deviceId.isNotEmpty ? _deviceId : 'OFFLINE_DEVICE_1';
      final savedStatus = prefs.getString('matrix_device_status_$devId') ?? 'Unverified';
      final mockFingerprint = formatFingerprint('offline_key_${devId.toLowerCase()}');
      _currentDeviceFingerprint = mockFingerprint;
      _isCurrentDeviceVerified = (savedStatus == 'Verified');

      _devices = [
        MatrixDevice(
          deviceId: devId,
          displayName: 'Current Device (Offline Mock)',
          verificationStatus: savedStatus,
          fingerprint: mockFingerprint,
          isCurrent: true,
          lastSeenIp: '127.0.0.1',
          lastSeenTs: DateTime.now().millisecondsSinceEpoch,
        ),
      ];
      notifyListeners();
      return;
    }

    try {
      final uri = Uri.parse('$_homeserver/_matrix/client/v3/devices');
      final response = await _client.get(
        uri,
        headers: {'Authorization': 'Bearer $_accessToken'},
      );

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        final List<dynamic> deviceList = data['devices'] ?? [];

        Map<String, dynamic> deviceKeys = {};
        try {
          final keysUri = Uri.parse('$_homeserver/_matrix/client/v3/keys/query');
          final keysRes = await _client.post(
            keysUri,
            headers: {
              'Authorization': 'Bearer $_accessToken',
              'Content-Type': 'application/json',
            },
            body: jsonEncode({
              'device_keys': {
                _username: deviceList.map((d) => (d as Map)['device_id']).toList(),
              }
            }),
          );
          if (keysRes.statusCode == 200) {
            final kData = jsonDecode(keysRes.body);
            deviceKeys = (kData['device_keys']?[_username] as Map<String, dynamic>?) ?? {};
          }
        } catch (e) {
          debugPrint('Error querying device keys: $e');
        }

        _devices = deviceList.map((d) {
          final devMap = d as Map<String, dynamic>;
          final devId = devMap['device_id'] as String;
          final isCurr = (devId == _deviceId);

          final savedStatus = prefs.getString('matrix_device_status_$devId') ?? 'Unverified';

          final keyMap = deviceKeys[devId] as Map<String, dynamic>?;
          final rawKey = keyMap?['keys']?['ed25519:$devId'] as String?;
          final fingerprint = (rawKey != null && rawKey.isNotEmpty)
              ? formatFingerprint(rawKey)
              : '';

          if (isCurr) {
            _currentDeviceFingerprint = fingerprint;
            _isCurrentDeviceVerified = (savedStatus == 'Verified');
          }

          return MatrixDevice.fromMap({
            ...devMap,
            'verification_status': savedStatus,
            'fingerprint': fingerprint,
          }, currentDeviceId: _deviceId);
        }).toList();
      }
    } catch (e) {
      debugPrint('Error fetching Matrix devices: $e');
    }
    notifyListeners();
  }


  Future<SecretStorageKeyDescription> fetchSecretStorageKey() async {
    if (!_isLoggedIn) throw StateError('Not logged in');

    final encodedUser = Uri.encodeComponent(_username);
    final defUri = Uri.parse('$_homeserver/_matrix/client/v3/user/$encodedUser/account_data/m.secret_storage.default_key');
    
    final defRes = await _client.get(defUri, headers: {'Authorization': 'Bearer $_accessToken'});
    if (defRes.statusCode != 200) {
      if (defRes.statusCode == 404) {
        throw const MatrixSsssNotConfiguredException('No default secret storage key configured');
      }
      throw Exception('Failed to fetch secret storage default key (HTTP ${defRes.statusCode})');
    }
    
    final defData = jsonDecode(defRes.body);
    final keyId = defData['key'] as String?;
    if (keyId == null || keyId.isEmpty) {
      throw const MatrixSsssNotConfiguredException('Default key ID missing');
    }

    final encodedKeyId = Uri.encodeComponent('m.secret_storage.key.$keyId');
    final keyUri = Uri.parse('$_homeserver/_matrix/client/v3/user/$encodedUser/account_data/$encodedKeyId');
    final keyRes = await _client.get(keyUri, headers: {'Authorization': 'Bearer $_accessToken'});
    if (keyRes.statusCode != 200) {
      throw Exception('Failed to fetch secret storage key description');
    }

    final keyData = jsonDecode(keyRes.body) as Map<String, dynamic>;
    if (keyData['algorithm'] != 'm.secret_storage.v1.aes-hmac-sha2') {
      throw Exception('Unsupported secret storage algorithm');
    }

    return SecretStorageKeyDescription.fromJson(keyId, keyData);
  }

  /// Verifies current device using a Matrix Base58 Security Key or Recovery Passphrase.
  Future<bool> verifyCurrentDeviceWithSecurityKey(String securityKeyOrPassphrase) async {
    final cleaned = securityKeyOrPassphrase.trim();
    if (cleaned.isEmpty) {
      throw Exception('Security Key or Passphrase cannot be empty');
    }

    final prefs = await SharedPreferences.getInstance();

    if (_isOffline) {
      if (cleaned.length < 6) {
        throw Exception('Invalid Security Key or Passphrase format');
      }
      _isCurrentDeviceVerified = true;
      await prefs.setString('matrix_device_status_$_deviceId', 'Verified');
      await prefs.remove('matrix_device_prev_status_$_deviceId');
      _devices = _devices.map((d) {
        if (d.deviceId == _deviceId || d.isCurrent) {
          return d.copyWith(verificationStatus: 'Verified');
        }
        return d;
      }).toList();
      notifyListeners();
      return true;
    }

    if (!_isLoggedIn) throw StateError('Not logged in');

    final description = await fetchSecretStorageKey();
    
    final Uint8List keyBytes;
    final isRecoveryKey = MatrixRecoveryKey.looksLike(cleaned);

    if (isRecoveryKey) {
      Uint8List? resolved;
      try {
        final decoded = MatrixRecoveryKey.decode(cleaned);
        if (await MatrixSecretStorage.checkKey(decoded, description)) {
          resolved = decoded;
        }
      } on FormatException catch (_) {
        // Fall through to try as passphrase if available
      }

      if (resolved == null && description.passphrase != null) {
        try {
          final derived = await MatrixSecretStorage.deriveKeyFromPassphrase(
            cleaned,
            description.passphrase!,
          );
          if (await MatrixSecretStorage.checkKey(derived, description)) {
            resolved = derived;
          }
        } on FormatException catch (_) {}
      }

      if (resolved == null) {
        throw const FormatException('Wrong security key or passphrase');
      }
      keyBytes = resolved;
    } else {
      if (description.passphrase == null) {
        throw const FormatException('This key does not use a passphrase');
      }
      final derived = await MatrixSecretStorage.deriveKeyFromPassphrase(
        cleaned,
        description.passphrase!,
      );
      if (!await MatrixSecretStorage.checkKey(derived, description)) {
        throw const FormatException('Wrong security key or passphrase');
      }
      keyBytes = derived;
    }

    final encodedUser = Uri.encodeComponent(_username);
    final csUri = Uri.parse('$_homeserver/_matrix/client/v3/user/$encodedUser/account_data/m.cross_signing.self_signing');
    final csRes = await _client.get(csUri, headers: {'Authorization': 'Bearer $_accessToken'});
    if (csRes.statusCode != 200) {
      throw Exception('Failed to fetch self-signing key');
    }
    final csData = jsonDecode(csRes.body);
    final payload = csData['encrypted']?[description.keyId] as Map<String, dynamic>?;
    if (payload == null) {
      throw const FormatException('Missing encrypted self-signing key');
    }

    final decryptedBase64 = await MatrixSecretStorage.decrypt(keyBytes, 'm.cross_signing.self_signing', payload);
    final decryptedSeed = decodeBase64Unpadded(decryptedBase64);
    if (decryptedSeed.length != 32) throw const FormatException('Invalid self-signing key length');

    final keys = await MatrixDeviceKeys.loadOrCreate(
      userId: _username,
      deviceId: _deviceId,
      store: _deviceKeyStore,
    );
    _deviceKeys = keys;
    
    final keysQuery = await queryKeys([_username]);
    final deviceKeyObj = keysQuery['device_keys']?[_username]?[_deviceId] as Map<String, dynamic>?;
    final masterKeyObj = keysQuery['master_keys']?[_username] as Map<String, dynamic>?;

    if (deviceKeyObj == null || masterKeyObj == null) {
      throw Exception('Could not retrieve device or master key');
    }

    if (deviceKeyObj['user_id'] != _username ||
        deviceKeyObj['device_id'] != _deviceId ||
        deviceKeyObj['keys']?['ed25519:$_deviceId'] != keys.ed25519PublicKey ||
        deviceKeyObj['keys']?['curve25519:$_deviceId'] != keys.curve25519PublicKey) {
      throw const FormatException('Server-supplied device key does not match local device key');
    }

    final sskKeyPair = await Ed25519().newKeyPairFromSeed(decryptedSeed);
    final sskPubKey = await sskKeyPair.extractPublicKey();
    final sskPublicKeyBase64 = encodeBase64Unpadded(sskPubKey.bytes);

    final signedDevice = Map<String, dynamic>.from(deviceKeyObj);
    final signedDeviceWithSelf = await signJson(
      signedDevice,
      seed: decryptedSeed,
      userId: _username,
      keyId: sskPublicKeyBase64,
    );

    String masterPublicKey = '';
    final mkKeys = masterKeyObj['keys'] as Map<String, dynamic>? ?? {};
    for (final entry in mkKeys.entries) {
      if (entry.key.startsWith('ed25519:')) {
        masterPublicKey = entry.value;
        break;
      }
    }
    if (masterPublicKey.isEmpty) {
      throw Exception('Master key public key not found');
    }

    final signedMasterWithDevice = await _deviceKeys!.sign(Map<String, dynamic>.from(masterKeyObj));

    final sigUri = Uri.parse('$_homeserver/_matrix/client/v3/keys/signatures/upload');
    final sigRes = await _client.post(
      sigUri,
      headers: {
        'Authorization': 'Bearer $_accessToken',
        'Content-Type': 'application/json',
      },
      body: jsonEncode({
        _username: {
          _deviceId: signedDeviceWithSelf,
          masterPublicKey: signedMasterWithDevice,
        }
      }),
    );

    if (sigRes.statusCode != 200) {
      throw Exception('Signature upload failed');
    }
    final sigData = jsonDecode(sigRes.body);
    final failures = sigData['failures'] as Map<String, dynamic>? ?? {};
    if (failures.isNotEmpty) {
      throw Exception('Failed to upload some signatures: $failures');
    }

    _isCurrentDeviceVerified = true;
    await prefs.setString('matrix_device_status_$_deviceId', 'Verified');
    await prefs.remove('matrix_device_prev_status_$_deviceId');
    _devices = _devices.map((d) {
      if (d.deviceId == _deviceId || d.isCurrent) {
        return d.copyWith(verificationStatus: 'Verified');
      }
      return d;
    }).toList();
    notifyListeners();
    return true;
  }


  Future<void> renameDevice(String targetDeviceId, String newDisplayName) async {
    final trimmedName = newDisplayName.trim();
    if (trimmedName.isEmpty) return;

    if (!_isOffline && _isLoggedIn) {
      try {
        final uri = Uri.parse('$_homeserver/_matrix/client/v3/devices/$targetDeviceId');
        await _client.put(
          uri,
          headers: {
            'Authorization': 'Bearer $_accessToken',
            'Content-Type': 'application/json',
          },
          body: jsonEncode({'display_name': trimmedName}),
        );
      } catch (e) {
        debugPrint('Error renaming device $targetDeviceId on homeserver: $e');
      }
    }

    _devices = _devices.map((d) {
      if (d.deviceId == targetDeviceId) {
        return d.copyWith(displayName: trimmedName);
      }
      return d;
    }).toList();
    notifyListeners();
  }

  Future<void> deleteDevice(String targetDeviceId) async {
    if (!_isOffline && _isLoggedIn) {
      try {
        final uri = Uri.parse('$_homeserver/_matrix/client/v3/devices/$targetDeviceId');
        await _client.delete(
          uri,
          headers: {'Authorization': 'Bearer $_accessToken'},
        );
      } catch (e) {
        debugPrint('Error deleting device $targetDeviceId on homeserver: $e');
      }
    }

    _devices = _devices.where((d) => d.deviceId != targetDeviceId).toList();

    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('matrix_device_status_$targetDeviceId');
    await prefs.remove('matrix_device_prev_status_$targetDeviceId');
    
    await MatrixDeviceKeys.deleteKeys(deviceId: targetDeviceId, store: _deviceKeyStore);

    if (targetDeviceId == _deviceId) {
      await logout();
    } else {
      notifyListeners();
    }
  }

  Future<void> blockDevice(String targetDeviceId, bool blocked) async {
    final prefs = await SharedPreferences.getInstance();

    if (blocked) {
      final currentStatus = _devices
              .where((d) => d.deviceId == targetDeviceId)
              .map((d) => d.verificationStatus)
              .firstOrNull ??
          prefs.getString('matrix_device_status_$targetDeviceId') ??
          'Unverified';

      if (currentStatus != 'Blocked') {
        await prefs.setString('matrix_device_prev_status_$targetDeviceId', currentStatus);
      }

      await prefs.setString('matrix_device_status_$targetDeviceId', 'Blocked');

      _devices = _devices.map((d) {
        if (d.deviceId == targetDeviceId) {
          return d.copyWith(verificationStatus: 'Blocked');
        }
        return d;
      }).toList();

      if (targetDeviceId == _deviceId) {
        _isCurrentDeviceVerified = false;
      }
    } else {
      final restoredStatus = prefs.getString('matrix_device_prev_status_$targetDeviceId') ?? 'Unverified';
      await prefs.setString('matrix_device_status_$targetDeviceId', restoredStatus);
      await prefs.remove('matrix_device_prev_status_$targetDeviceId');

      _devices = _devices.map((d) {
        if (d.deviceId == targetDeviceId) {
          return d.copyWith(verificationStatus: restoredStatus);
        }
        return d;
      }).toList();

      if (targetDeviceId == _deviceId) {
        _isCurrentDeviceVerified = (restoredStatus == 'Verified');
      }
    }

    notifyListeners();
  }

  Future<void> verifyDevice(String targetDeviceId, String status) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('matrix_device_status_$targetDeviceId', status);
    if (status != 'Blocked') {
      await prefs.remove('matrix_device_prev_status_$targetDeviceId');
    }

    _devices = _devices.map((d) {
      if (d.deviceId == targetDeviceId) {
        return d.copyWith(verificationStatus: status);
      }
      return d;
    }).toList();

    if (targetDeviceId == _deviceId) {
      _isCurrentDeviceVerified = (status == 'Verified');
    }

    notifyListeners();
  }

  Future<void> uploadKeys() async {
    if (_isOffline || !_isLoggedIn) return;

    try {
      final keys = await MatrixDeviceKeys.loadOrCreate(
        userId: _username,
        deviceId: _deviceId,
        store: _deviceKeyStore,
      );
      _deviceKeys = keys;
      final signedDeviceKeys =
          await keys.sign(keys.toDeviceKeysJson());

      final uri = Uri.parse('$_homeserver/_matrix/client/v3/keys/upload');
      final response = await _client.post(
        uri,
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $_accessToken',
        },
        body: jsonEncode({
          'device_keys': signedDeviceKeys,
        }),
      );
      if (response.statusCode != 200) {
        debugPrint('Matrix keys upload failed (${response.statusCode}): ${response.body}');
      }
    } catch (e) {
      debugPrint('Error uploading device keys: $e');
    }
  }

  Future<Map<String, dynamic>> queryKeys(List<String> userIds) async {
    if (_isOffline || !_isLoggedIn) return {};

    try {
      final uri = Uri.parse('$_homeserver/_matrix/client/v3/keys/query');
      final response = await _client.post(
        uri,
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $_accessToken',
        },
        body: jsonEncode({
          'device_keys': {
            for (var uid in userIds) uid: [],
          },
        }),
      );

      if (response.statusCode == 200) {
        return jsonDecode(response.body) as Map<String, dynamic>;
      }
    } catch (e) {
      debugPrint('Error querying user device keys: $e');
    }
    return {};
  }

  // Helper to handle Matrix unauthorized/token invalidation responses
  Future<void> _handleUnauthorizedResponse() async {
    debugPrint('Matrix session unauthorized (M_UNKNOWN_TOKEN/401). Invalidating session.');
    await logout();
  }

  // --- Matrix Sync Loop & Event Handling ---

  int _syncRetryBackoffMs = 0;

  /// Calculates exponential backoff with jitter for retries.
  /// Initial delay 2s, doubling up to max 60s, ±20% jitter.
  @visibleForTesting
  int calculateBackoff(int currentBackoffMs) {
    if (currentBackoffMs == 0) return 2000;
    final next = (currentBackoffMs * 2).clamp(2000, 60000);
    return next;
  }

  Future<void> syncJoinedRooms({int timeoutMs = 30000}) async {
    if (_isOffline || !_isLoggedIn) return;

    try {
      var syncUrl = '$_homeserver/_matrix/client/v3/sync?timeout=$timeoutMs';
      if (_syncToken.isNotEmpty) {
        syncUrl += '&since=$_syncToken';
      }

      final response = await _client.get(
        Uri.parse(syncUrl),
        headers: {'Authorization': 'Bearer $_accessToken'},
      );

      if (response.statusCode == 200) {
        _syncRetryBackoffMs = 0; // Reset backoff on success
        final data = jsonDecode(response.body) as Map<String, dynamic>;
        _syncToken = data['next_batch'] as String? ?? _syncToken;

        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('matrix_sync_token', _syncToken);

        await flushPendingEvents();

        final rooms = data['rooms']?['join'] as Map<String, dynamic>? ?? {};
        final existingSchedules = {
          for (final s in await dbService.getSchedules()) s.scheduleId: s,
        };
        final existingOrgs = {
          for (final o in await dbService.getOrganizations()) o.orgId: o,
        };
        final roomNames = <String, String>{};
        final roomsWithExplicitSchedule = <String>{};
        final locationPolicies = <String, bool>{};
        final pendingCircles = <Map<String, String>>[];

        // Pass 1: restore room names, families, organizations, and schedules (parent rows first for FKs).
        for (final roomId in rooms.keys) {
          final roomData = rooms[roomId] as Map<String, dynamic>;
          final stateEvents = roomData['state']?['events'] as List<dynamic>? ?? [];
          final timelineEvents = roomData['timeline']?['events'] as List<dynamic>? ?? [];

          for (final event in [...stateEvents, ...timelineEvents]) {
            if (event is! Map<String, dynamic>) continue;
            final type = event['type'] as String?;
            final content = event['content'] as Map<String, dynamic>? ?? {};
            final stateKey = event['state_key'] as String? ?? '';

            if (type == 'm.room.name') {
              final name = content['name'] as String?;
              if (name != null && name.isNotEmpty) {
                roomNames[roomId] = name;
              }
            } else if (type == 'org.carpool.family.profile') {
              final familyMatrixId = stateKey.isNotEmpty
                  ? stateKey
                  : (event['sender'] as String? ?? '');
              await _ingestFamilyProfile(familyMatrixId, content);
            } else if (type == 'org.carpool.organization') {
              final orgId = (content['org_id'] as String?)?.isNotEmpty == true
                  ? content['org_id'] as String
                  : roomId;
              final org = Organization(
                orgId: orgId,
                name: content['name'] as String? ?? roomNames[roomId] ?? 'Organization ($roomId)',
                icalFeedUrl: content['ical_feed_url'] as String? ?? '',
                matrixSpaceId: roomId,
                homeserverUrl: _homeserver,
                locationPrivacyEnforced: content['location_privacy_enforced'] == true ||
                    existingOrgs[orgId]?.locationPrivacyEnforced == true,
                additionalIcalFeedsJson: content['additional_ical_feeds_json'] as String? ?? '',
              );
              await dbService.insertOrganization(org);
              existingOrgs[orgId] = org;
            } else if (type == 'org.carpool.location_policy') {
              locationPolicies[roomId] = content['location_privacy_enforced'] == true;
            } else if (type == 'org.carpool.schedules') {
              final schedId = stateKey.isNotEmpty ? stateKey : roomId;
              final dest = content['destination'] as Map<String, dynamic>? ?? {};
              final schedule = Schedule(
                scheduleId: schedId,
                title: content['title'] as String? ?? roomNames[roomId] ?? 'Matrix Schedule ($schedId)',
                icalFeedUrl: content['ical_feed_url'] as String? ?? '',
                latitude: (dest['latitude'] as num?)?.toDouble() ?? 0.0,
                longitude: (dest['longitude'] as num?)?.toDouble() ?? 0.0,
                addressText: dest['address_text'] as String? ?? '',
                homeserverUrl: _homeserver,
              );
              await dbService.insertSchedule(schedule);
              existingSchedules[schedId] = schedule;
              roomsWithExplicitSchedule.add(roomId);
            } else if (type == 'm.space.child' && stateKey.isNotEmpty) {
              pendingCircles.add({
                'org_id': roomId,
                'circle_id': stateKey,
                'name': content['name'] as String? ?? '',
                'pickup_address': content['pickup_address'] as String? ?? '',
              });
            }
          }
        }

        // Apply location privacy policies to restored organizations.
        for (final entry in locationPolicies.entries) {
          final org = existingOrgs[entry.key];
          if (org != null) {
            final updated = Organization(
              orgId: org.orgId,
              name: org.name,
              icalFeedUrl: org.icalFeedUrl,
              matrixSpaceId: org.matrixSpaceId,
              homeserverUrl: org.homeserverUrl,
              locationPrivacyEnforced: entry.value,
              additionalIcalFeedsJson: org.additionalIcalFeedsJson,
            );
            await dbService.insertOrganization(updated);
            existingOrgs[entry.key] = updated;
          }
        }

        // Pass 2: restore circles, fallback schedules, participants, signups, claims, transfers, announcements, attendance, and chat.
        for (final circleInfo in pendingCircles) {
          final orgId = circleInfo['org_id']!;
          if (!existingOrgs.containsKey(orgId)) continue;
          final circleId = circleInfo['circle_id']!;
          final circleName = circleInfo['name']!.isNotEmpty
              ? circleInfo['name']!
              : (roomNames[circleId] ?? 'Carpool Circle ($circleId)');
          await dbService.insertCarpoolCircle(CarpoolCircle(
            circleId: circleId,
            orgId: orgId,
            name: circleName,
            matrixRoomId: circleId,
            pickupAddress: circleInfo['pickup_address'] ?? '',
          ));
        }

        for (final roomId in rooms.keys) {
          final roomData = rooms[roomId] as Map<String, dynamic>;
          final stateEvents = roomData['state']?['events'] as List<dynamic>? ?? [];
          final timelineEvents = roomData['timeline']?['events'] as List<dynamic>? ?? [];

          // Only insert a fallback schedule if none exists yet (preserves real titles/coords on incremental sync).
          if (!roomsWithExplicitSchedule.contains(roomId) && !existingSchedules.containsKey(roomId)) {
            final fallbackOrg = existingOrgs[roomId];
            final fallback = Schedule(
              scheduleId: roomId,
              title: roomNames[roomId] ?? fallbackOrg?.name ?? 'Matrix Circle ($roomId)',
              icalFeedUrl: fallbackOrg?.icalFeedUrl ?? '',
              latitude: 0.0,
              longitude: 0.0,
              addressText: roomNames[roomId] ?? fallbackOrg?.name ?? 'Matrix Room Circle',
              homeserverUrl: _homeserver,
            );
            await dbService.insertSchedule(fallback);
            existingSchedules[roomId] = fallback;
          } else if (!roomsWithExplicitSchedule.contains(roomId) &&
              roomNames.containsKey(roomId) &&
              existingSchedules[roomId] != null) {
            final prev = existingSchedules[roomId]!;
            if (prev.title != roomNames[roomId]) {
              final renamed = Schedule(
                scheduleId: prev.scheduleId,
                title: roomNames[roomId]!,
                icalFeedUrl: prev.icalFeedUrl,
                latitude: prev.latitude,
                longitude: prev.longitude,
                addressText: prev.addressText,
                homeserverUrl: prev.homeserverUrl,
              );
              await dbService.insertSchedule(renamed);
              existingSchedules[roomId] = renamed;
            }
          }

          for (final event in [...stateEvents, ...timelineEvents]) {
            if (event is! Map<String, dynamic>) continue;
            final type = event['type'] as String?;
            final content = event['content'] as Map<String, dynamic>? ?? {};
            final eventId = event['event_id'] as String?;
            final originTs = event['origin_server_ts'] as int? ?? DateTime.now().millisecondsSinceEpoch;

            if (type == 'org.carpool.org_participants') {
              final rawList = content['participants'] as List<dynamic>? ?? [];
              for (final item in rawList) {
                if (item is! Map<String, dynamic>) continue;
                final memberId = item['member_id'] as String?;
                if (memberId == null || memberId.isEmpty) continue;
                await dbService.insertOrgParticipant(OrganizationParticipant(
                  id: item['id'] as String? ?? '${roomId}_$memberId',
                  orgId: item['org_id'] as String? ?? roomId,
                  memberId: memberId,
                  circleId: item['circle_id'] as String? ?? '',
                ));
              }
            } else if (type == 'org.carpool.signup') {
              if (content.containsKey('member_id')) {
                final signup = Signup(
                  id: eventId ?? _nextUniqueId('signup_'),
                  scheduleId: roomId,
                  eventTimestamp: content['event_timestamp'] as int? ?? originTs,
                  memberId: content['member_id'] as String,
                  role: content['role'] as String? ?? 'rider',
                  status: content['status'] as String? ?? 'scheduled',
                  seatCapacity: content['seat_capacity'] as int? ?? 4,
                  equipmentTags: content['equipment_tags'] as String? ?? '',
                  boosterCount: content['booster_count'] as int? ?? 0,
                  claimedByDriverId: content['claimed_by_driver_id'] as String? ?? '',
                  handoffPinRequired: content['handoff_pin_required'] as bool? ?? false,
                  transferredFromDriverId: content['transferred_from_driver_id'] as String? ?? '',
                );
                await dbService.insertSignup(signup);
              }
            } else if (type == 'org.carpool.claim_ride') {
              final passengerId = content['passenger_member_id'] as String?;
              final driverId = content['driver_member_id'] as String?;
              final eventTs = content['event_timestamp'] as int?;
              if (passengerId != null && driverId != null && eventTs != null) {
                final matches = (await dbService.getSignupsByEvent(roomId, eventTs))
                    .where((s) => s.memberId == passengerId);
                for (final s in matches) {
                  await dbService.insertSignup(Signup(
                    id: s.id,
                    scheduleId: s.scheduleId,
                    eventTimestamp: s.eventTimestamp,
                    memberId: s.memberId,
                    role: s.role,
                    status: 'claimed',
                    seatCapacity: s.seatCapacity,
                    equipmentTags: s.equipmentTags,
                    boosterCount: s.boosterCount,
                    claimedByDriverId: driverId,
                    handoffPinRequired: s.handoffPinRequired,
                    handoffPin: s.handoffPin,
                    transferredFromDriverId: s.transferredFromDriverId,
                  ));
                }
              }
            } else if (type == 'org.carpool.transfer_route') {
              final fromDriverId = content['from_driver_id'] as String?;
              final toDriverId = content['to_driver_id'] as String?;
              final eventTs = content['event_timestamp'] as int?;
              final passengerIds = (content['passenger_ids'] as List<dynamic>?)?.cast<String>();
              if (fromDriverId != null && toDriverId != null && eventTs != null) {
                final matches = (await dbService.getSignupsByEvent(roomId, eventTs)).where((s) =>
                    passengerIds != null ? passengerIds.contains(s.memberId) : s.claimedByDriverId == fromDriverId);
                for (final s in matches) {
                  await dbService.insertSignup(Signup(
                    id: s.id,
                    scheduleId: s.scheduleId,
                    eventTimestamp: s.eventTimestamp,
                    memberId: s.memberId,
                    role: s.role,
                    status: 'claimed',
                    seatCapacity: s.seatCapacity,
                    equipmentTags: s.equipmentTags,
                    boosterCount: s.boosterCount,
                    claimedByDriverId: toDriverId,
                    handoffPinRequired: s.handoffPinRequired,
                    handoffPin: s.handoffPin,
                    transferredFromDriverId: fromDriverId,
                  ));
                }
              }
            } else if (type == 'org.carpool.schedule_announcement' || type == 'org.carpool.urgent_alert') {
              final title = content['title'] as String? ?? '';
              final message = content['message'] as String? ?? '';
              if (title.isNotEmpty || message.isNotEmpty) {
                await dbService.insertAnnouncement(Announcement(
                  id: eventId ?? _nextUniqueId('ann_'),
                  scheduleId: roomId,
                  title: title,
                  message: message,
                  isUrgent: type == 'org.carpool.urgent_alert' || content['is_urgent'] == true,
                  timestamp: content['timestamp'] as int? ?? originTs,
                ));
              }
            } else if (type == 'org.carpool.checkin') {
              final memberId = content['member_id'] as String?;
              final checkInType = content['checkin_type'] as String?;
              if (memberId != null && checkInType != null) {
                await dbService.insertAttendanceRecord(AttendanceRecord(
                  id: eventId ?? _nextUniqueId('att_', suffix: '_$memberId'),
                  scheduleId: content['schedule_id'] as String? ?? roomId,
                  eventTimestamp: content['schedule_event_timestamp'] as int? ??
                      content['event_timestamp'] as int? ??
                      originTs,
                  memberId: memberId,
                  checkInType: checkInType,
                  timestamp: content['event_timestamp'] as int? ?? originTs,
                  driverId: content['driver_id'] as String? ?? event['sender'] as String? ?? '',
                ));
              }
            } else if (type == 'm.room.message' && content['msgtype'] == 'm.text') {
              final body = content['body'] as String? ?? '';
              final sender = event['sender'] as String? ?? 'unknown';
              if (body.isNotEmpty) {
                await dbService.insertChatMessage(ChatMessage(
                  id: eventId ?? _nextUniqueId('msg_'),
                  roomId: roomId,
                  senderId: sender,
                  senderName: content['sender_name'] as String? ?? sender,
                  content: body,
                  timestamp: originTs,
                ));
              }
            }
          }
        }
        notifyListeners();
      } else if (response.statusCode == 401) {
        await _handleUnauthorizedResponse();
      } else if (response.statusCode == 429) {
        final errJson = jsonDecode(response.body);
        final retryAfterMs = errJson['retry_after_ms'] as int? ?? 5000;
        debugPrint('Matrix sync rate limited (429). Retrying after ${retryAfterMs}ms');
        _syncRetryBackoffMs = retryAfterMs;
      } else {
        _syncRetryBackoffMs = calculateBackoff(_syncRetryBackoffMs);
        debugPrint('Matrix sync failed (${response.statusCode}). Next backoff: ${_syncRetryBackoffMs}ms');
      }
    } catch (e) {
      _syncRetryBackoffMs = calculateBackoff(_syncRetryBackoffMs);
      debugPrint('Error syncing Matrix events: $e. Next backoff: ${_syncRetryBackoffMs}ms');
    }
  }

  // --- Event Dispatching ---

  Future<void> sendSignup(
    String scheduleId,
    String memberId,
    String role,
    String status,
    int eventTimestamp, {
    String equipmentTags = '',
    int boosterCount = 0,
    int seatCapacity = 4,
    String claimedByDriverId = '',
    bool handoffPinRequired = false,
    String handoffPin = '',
    String transferredFromDriverId = '',
  }) async {
    final signup = Signup(
      id: _nextUniqueId('signup_'),
      scheduleId: scheduleId,
      eventTimestamp: eventTimestamp,
      memberId: memberId,
      role: role,
      status: status,
      seatCapacity: seatCapacity,
      equipmentTags: equipmentTags,
      boosterCount: boosterCount,
      claimedByDriverId: claimedByDriverId,
      handoffPinRequired: handoffPinRequired,
      handoffPin: handoffPin,
      transferredFromDriverId: transferredFromDriverId,
    );
    await dbService.insertSignup(signup);

    if (!_isOffline && _isLoggedIn) {
      final txnId = _nextUniqueId('m');
      final uri = Uri.parse('$_homeserver/_matrix/client/v3/rooms/$scheduleId/send/org.carpool.signup/$txnId');

      await _client.put(
        uri,
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $_accessToken',
        },
        body: jsonEncode({
          'member_id': memberId,
          'role': role,
          'status': status,
          'event_timestamp': eventTimestamp,
          'seat_capacity': seatCapacity,
          'equipment_tags': equipmentTags,
          'booster_count': boosterCount,
          'claimed_by_driver_id': claimedByDriverId,
          'handoff_pin_required': handoffPinRequired,
          'transferred_from_driver_id': transferredFromDriverId,
        }),
      );
    }
    notifyListeners();
  }

  // --- Phase 8: Ride Claiming, Handoff PIN & Emergency Transfers (US-209, US-212, US-213) ---

  Future<void> claimPassengerRide(
    String scheduleId,
    int eventTimestamp,
    String passengerMemberId,
    String driverMemberId,
  ) async {
    final signups = await dbService.getSignups(scheduleId);
    final existing = signups.where((s) => s.eventTimestamp == eventTimestamp && s.memberId == passengerMemberId).toList();
    if (existing.isNotEmpty) {
      final s = existing.first;
      final updated = Signup(
        id: s.id,
        scheduleId: s.scheduleId,
        eventTimestamp: s.eventTimestamp,
        memberId: s.memberId,
        role: s.role,
        status: 'claimed',
        seatCapacity: s.seatCapacity,
        equipmentTags: s.equipmentTags,
        boosterCount: s.boosterCount,
        claimedByDriverId: driverMemberId,
        handoffPinRequired: s.handoffPinRequired,
        handoffPin: s.handoffPin,
        transferredFromDriverId: s.transferredFromDriverId,
      );
      await dbService.insertSignup(updated);

      if (!_isOffline && _isLoggedIn) {
        final txnId = _nextUniqueId('m');
        final uri = Uri.parse('$_homeserver/_matrix/client/v3/rooms/$scheduleId/send/org.carpool.claim_ride/$txnId');
        await _client.put(
          uri,
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer $_accessToken',
          },
          body: jsonEncode({
            'passenger_member_id': passengerMemberId,
            'driver_member_id': driverMemberId,
            'event_timestamp': eventTimestamp,
          }),
        );
      }
    }
    notifyListeners();
  }

  Future<void> transferRouteSegment(
    String scheduleId,
    int eventTimestamp,
    String fromDriverId,
    String toDriverId, {
    List<String>? passengerMemberIds,
  }) async {
    final signups = await dbService.getSignups(scheduleId);
    final targetSignups = signups.where((s) =>
        s.eventTimestamp == eventTimestamp &&
        (passengerMemberIds != null
            ? passengerMemberIds.contains(s.memberId)
            : s.claimedByDriverId == fromDriverId)).toList();

    for (final s in targetSignups) {
      final updated = Signup(
        id: s.id,
        scheduleId: s.scheduleId,
        eventTimestamp: s.eventTimestamp,
        memberId: s.memberId,
        role: s.role,
        status: 'claimed',
        seatCapacity: s.seatCapacity,
        equipmentTags: s.equipmentTags,
        boosterCount: s.boosterCount,
        claimedByDriverId: toDriverId,
        handoffPinRequired: s.handoffPinRequired,
        handoffPin: s.handoffPin,
        transferredFromDriverId: fromDriverId,
      );
      await dbService.insertSignup(updated);
    }

    if (!_isOffline && _isLoggedIn) {
      final txnId = _nextUniqueId('m');
      final uri = Uri.parse('$_homeserver/_matrix/client/v3/rooms/$scheduleId/send/org.carpool.transfer_route/$txnId');
      await _client.put(
        uri,
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $_accessToken',
        },
        body: jsonEncode({
          'from_driver_id': fromDriverId,
          'to_driver_id': toDriverId,
          'event_timestamp': eventTimestamp,
          'passenger_ids': passengerMemberIds ?? targetSignups.map((s) => s.memberId).toList(),
        }),
      );
    }
    notifyListeners();
  }

  // --- Phase 6: Announcements & Urgent Alerts (US-309, US-311) ---

  Future<void> sendScheduleAnnouncement(
    String scheduleId,
    String title,
    String message, {
    bool isUrgent = false,
  }) async {
    final announcement = Announcement(
      id: _nextUniqueId('ann_'),
      scheduleId: scheduleId,
      title: title,
      message: message,
      isUrgent: isUrgent,
      timestamp: DateTime.now().millisecondsSinceEpoch,
    );
    await dbService.insertAnnouncement(announcement);

    if (!_isOffline && _isLoggedIn) {
      final txnId = _nextUniqueId('m');
      final eventType = isUrgent ? 'org.carpool.urgent_alert' : 'org.carpool.schedule_announcement';
      final uri = Uri.parse('$_homeserver/_matrix/client/v3/rooms/$scheduleId/send/$eventType/$txnId');

      try {
        await _client.put(
          uri,
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer $_accessToken',
          },
          body: jsonEncode({
            'title': title,
            'message': message,
            'is_urgent': isUrgent,
            'timestamp': announcement.timestamp,
          }),
        );
      } catch (e) {
        debugPrint('Error sending Matrix announcement: $e');
      }
    }
    notifyListeners();
  }

  // --- Phase 6: Leadership Transfer & Moderation Power Levels (US-313) ---

  Future<void> updateRoomPowerLevels(String roomId, String targetUserId, int powerLevel) async {
    if (_isOffline || !_isLoggedIn) {
      debugPrint('Offline/mock room power level update for $targetUserId -> $powerLevel in $roomId');
      notifyListeners();
      return;
    }

    try {
      final stateUri = Uri.parse('$_homeserver/_matrix/client/v3/rooms/$roomId/state/m.room.power_levels/');
      final response = await _client.get(
        stateUri,
        headers: {'Authorization': 'Bearer $_accessToken'},
      );

      Map<String, dynamic> powerLevelsContent = {
        'users': {
          _username: 100,
          targetUserId: powerLevel,
        },
        'users_default': 0,
        'events_default': 0,
        'state_default': 50,
        'ban': 50,
        'kick': 50,
        'redact': 50,
      };

      if (response.statusCode == 200) {
        powerLevelsContent = jsonDecode(response.body) as Map<String, dynamic>;
        final usersMap = Map<String, dynamic>.from(powerLevelsContent['users'] as Map? ?? {});
        usersMap[targetUserId] = powerLevel;
        powerLevelsContent['users'] = usersMap;
      }

      await _client.put(
        stateUri,
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $_accessToken',
        },
        body: jsonEncode(powerLevelsContent),
      );
    } catch (e) {
      debugPrint('Error updating Matrix room power levels: $e');
    }
    notifyListeners();
  }

  // --- Phase 6: Location Privacy Disclosure Policies (US-307) ---

  Future<void> updateLocationPrivacyPolicy(String orgId, bool enforcePrivacy) async {
    final existingOrg = await dbService.getOrganization(orgId);
    if (existingOrg != null) {
      final updatedOrg = Organization(
        orgId: existingOrg.orgId,
        name: existingOrg.name,
        icalFeedUrl: existingOrg.icalFeedUrl,
        matrixSpaceId: existingOrg.matrixSpaceId,
        homeserverUrl: existingOrg.homeserverUrl,
        locationPrivacyEnforced: enforcePrivacy,
        additionalIcalFeedsJson: existingOrg.additionalIcalFeedsJson,
      );
      await dbService.insertOrganization(updatedOrg);
    }

    if (!_isOffline && _isLoggedIn) {
      try {
        final uri = Uri.parse('$_homeserver/_matrix/client/v3/rooms/$orgId/state/org.carpool.location_policy/');
        await _client.put(
          uri,
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer $_accessToken',
          },
          body: jsonEncode({
            'location_privacy_enforced': enforcePrivacy,
            'updated_by': _username,
          }),
        );
      } catch (e) {
        debugPrint('Error updating location privacy policy: $e');
      }
    }
    notifyListeners();
  }

  // --- Phase 6: Attendance Tracking & Verification (US-312) ---

  Future<void> sendAttendanceCheckin(
    String scheduleId,
    int eventTimestamp,
    String memberId,
    String checkInType,
    String driverId,
  ) async {
    final record = AttendanceRecord(
      id: _nextUniqueId('att_', suffix: '_$memberId'),
      scheduleId: scheduleId,
      eventTimestamp: eventTimestamp,
      memberId: memberId,
      checkInType: checkInType,
      timestamp: DateTime.now().millisecondsSinceEpoch,
      driverId: driverId,
    );
    await dbService.insertAttendanceRecord(record);

    await sendCheckinEvent(
      scheduleId,
      memberId,
      checkInType,
      notes: 'Driver check-in: $checkInType',
      scheduleEventTimestamp: eventTimestamp,
      driverId: driverId,
    );
    notifyListeners();
  }

  // --- Phase 6: Onboarding QR & Deep Link Helper (US-306) ---

  String generateCircleShareUri(String circleId, String circleName) {
    final encodedId = Uri.encodeComponent(circleId);
    return 'https://matrix.to/#/$encodedId?name=${Uri.encodeComponent(circleName)}';
  }

  Future<void> sendLocation(String scheduleId, double lat, double lng, List<Map<String, dynamic>> etaUpdates) async {
    final payloadMap = {
      'schedule_id': scheduleId,
      'event_timestamp': DateTime.now().millisecondsSinceEpoch,
      'latitude': lat,
      'longitude': lng,
      'eta_updates': etaUpdates,
    };

    if (_isOffline || !_isLoggedIn) {
      final eventId = _nextUniqueId('pending_loc_');
      await dbService.insertPendingEvent(eventId, 'location_update', scheduleId, jsonEncode(payloadMap));
      notifyListeners();
      return;
    }

    try {
      final txnId = _nextUniqueId('m');
      final uri = Uri.parse('$_homeserver/_matrix/client/v3/rooms/$scheduleId/send/org.carpool.location/$txnId');

      final res = await _client.put(
        uri,
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $_accessToken',
        },
        body: jsonEncode(payloadMap),
      );
      if (res.statusCode != 200) {
        final eventId = _nextUniqueId('pending_loc_');
        await dbService.insertPendingEvent(eventId, 'location_update', scheduleId, jsonEncode(payloadMap));
      }
    } catch (e) {
      final eventId = _nextUniqueId('pending_loc_');
      await dbService.insertPendingEvent(eventId, 'location_update', scheduleId, jsonEncode(payloadMap));
    }
  }

  /// Sends driver-scoped location update to `org.carpool.location_encrypted`.
  ///
  /// NOTE: Payload coordinates are NOT yet cryptographically encrypted to the
  /// recipient driver's device keys; real Olm/Megolm E2EE integration is pending.
  Future<void> sendEncryptedLocation(
    String scheduleId,
    double lat,
    double lng,
    String assignedDriverMatrixId,
    List<Map<String, dynamic>> etaUpdates,
  ) async {
    final payloadMap = {
      'schedule_id': scheduleId,
      'event_timestamp': DateTime.now().millisecondsSinceEpoch,
      'encrypted_latitude': lat,
      'encrypted_longitude': lng,
      'recipient_driver': assignedDriverMatrixId,
      'eta_updates': etaUpdates,
    };

    if (_isOffline || !_isLoggedIn) {
      final eventId = _nextUniqueId('pending_enc_loc_');
      await dbService.insertPendingEvent(eventId, 'location_encrypted', scheduleId, jsonEncode(payloadMap));
      notifyListeners();
      return;
    }

    try {
      final txnId = _nextUniqueId('m');
      final uri = Uri.parse('$_homeserver/_matrix/client/v3/rooms/$scheduleId/send/org.carpool.location_encrypted/$txnId');

      final res = await _client.put(
        uri,
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $_accessToken',
        },
        body: jsonEncode(payloadMap),
      );
      if (res.statusCode != 200) {
        final eventId = _nextUniqueId('pending_enc_loc_');
        await dbService.insertPendingEvent(eventId, 'location_encrypted', scheduleId, jsonEncode(payloadMap));
      }
    } catch (e) {
      final eventId = _nextUniqueId('pending_enc_loc_');
      await dbService.insertPendingEvent(eventId, 'location_encrypted', scheduleId, jsonEncode(payloadMap));
    }
  }

  Future<void> sendCheckinEvent(
    String scheduleId,
    String memberId,
    String checkinType, {
    String? notes,
    int? scheduleEventTimestamp,
    String? driverId,
  }) async {
    final payloadMap = {
      'schedule_id': scheduleId,
      'member_id': memberId,
      'checkin_type': checkinType,
      'event_timestamp': DateTime.now().millisecondsSinceEpoch,
      if (scheduleEventTimestamp != null) 'schedule_event_timestamp': scheduleEventTimestamp,
      if (driverId != null && driverId.isNotEmpty) 'driver_id': driverId,
      'notes': notes ?? '',
    };

    if (_isOffline || !_isLoggedIn) {
      final eventId = _nextUniqueId('pending_checkin_');
      await dbService.insertPendingEvent(eventId, 'checkin', scheduleId, jsonEncode(payloadMap));
      notifyListeners();
      return;
    }

    try {
      final txnId = _nextUniqueId('m');
      final uri = Uri.parse('$_homeserver/_matrix/client/v3/rooms/$scheduleId/send/org.carpool.checkin/$txnId');

      final res = await _client.put(
        uri,
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $_accessToken',
        },
        body: jsonEncode(payloadMap),
      );
      if (res.statusCode != 200) {
        final eventId = _nextUniqueId('pending_checkin_');
        await dbService.insertPendingEvent(eventId, 'checkin', scheduleId, jsonEncode(payloadMap));
      }
    } catch (e) {
      final eventId = _nextUniqueId('pending_checkin_');
      await dbService.insertPendingEvent(eventId, 'checkin', scheduleId, jsonEncode(payloadMap));
    }
  }

  Future<void> sendAlert(String scheduleId, String alertType, String message) async {
    final payloadMap = {
      'schedule_id': scheduleId,
      'event_timestamp': DateTime.now().millisecondsSinceEpoch,
      'alert_type': alertType,
      'message': message,
    };

    if (_isOffline || !_isLoggedIn) {
      final eventId = _nextUniqueId('pending_alert_');
      await dbService.insertPendingEvent(eventId, 'delay_alert', scheduleId, jsonEncode(payloadMap));
      notifyListeners();
      return;
    }

    try {
      final txnId = _nextUniqueId('m');
      final uri = Uri.parse('$_homeserver/_matrix/client/v3/rooms/$scheduleId/send/org.carpool.alert/$txnId');

      final res = await _client.put(
        uri,
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $_accessToken',
        },
        body: jsonEncode(payloadMap),
      );
      if (res.statusCode != 200) {
        final eventId = _nextUniqueId('pending_alert_');
        await dbService.insertPendingEvent(eventId, 'delay_alert', scheduleId, jsonEncode(payloadMap));
      }
    } catch (e) {
      final eventId = _nextUniqueId('pending_alert_');
      await dbService.insertPendingEvent(eventId, 'delay_alert', scheduleId, jsonEncode(payloadMap));
    }
  }

  Future<void>? _activeFlush;

  Future<void> flushPendingEvents() async {
    if (_isOffline || !_isLoggedIn) return;
    if (_activeFlush != null) {
      await _activeFlush;
      return;
    }
    final flush = _runFlushPendingEvents();
    _activeFlush = flush;
    try {
      await flush;
    } finally {
      _activeFlush = null;
    }
  }

  Future<void> _runFlushPendingEvents() async {
    final pendingEvents = await dbService.getPendingEvents();
    if (pendingEvents.isEmpty) return;

    for (final event in pendingEvents) {
      final String id = event['id'] as String;
      final String eventType = event['event_type'] as String;
      final String scheduleId = event['schedule_id'] as String;
      final String payloadJson = event['payload_json'] as String;

      try {
        // Reuse the queued event ID as the Matrix txnId for idempotent retries.
        final txnId = Uri.encodeComponent(id);
        final String matrixEventType;
        switch (eventType) {
          case 'location_update':
            matrixEventType = 'org.carpool.location';
            break;
          case 'location_encrypted':
            matrixEventType = 'org.carpool.location_encrypted';
            break;
          case 'signup':
            matrixEventType = 'org.carpool.signup';
            break;
          case 'checkin':
            matrixEventType = 'org.carpool.checkin';
            break;
          case 'delay_alert':
          default:
            matrixEventType = 'org.carpool.alert';
            break;
        }

        final uri = Uri.parse('$_homeserver/_matrix/client/v3/rooms/$scheduleId/send/$matrixEventType/$txnId');
        final res = await _client.put(
          uri,
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer $_accessToken',
          },
          body: payloadJson,
        );

        if (res.statusCode == 200) {
          await dbService.deletePendingEvent(id);
        }
      } catch (e) {
        debugPrint('Error flushing pending event $id: $e');
      }
    }
  }

  Future<void> logout() async {
    final oldDeviceId = _deviceId;
    _isLoggedIn = false;
    _username = '';
    _accessToken = '';
    _deviceId = '';
    _syncToken = '';
    _devices = [];
    _isCurrentDeviceVerified = false;
    _currentDeviceFingerprint = '';
    _deviceKeys = null;
    _themeMode = 'light';
    _notificationSound = 'Default';

    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('matrix_access_token');
    await prefs.remove('matrix_username');
    await prefs.remove('matrix_device_id');
    await prefs.remove('matrix_sync_token');
    
    if (oldDeviceId.isNotEmpty) {
      await prefs.remove('matrix_device_status_$oldDeviceId');
      await prefs.remove('matrix_device_prev_status_$oldDeviceId');
      await MatrixDeviceKeys.deleteKeys(deviceId: oldDeviceId, store: _deviceKeyStore);
    }

    notifyListeners();
  }

  // --- US-304: Loose Coordination iCal Sync Protocol ---

  Future<bool> shouldSyncIcalFeed(String roomId, {int intervalMinutes = 120}) async {
    if (_isOffline || !_isLoggedIn) return true;

    try {
      final uri = Uri.parse('$_homeserver/_matrix/client/v3/rooms/$roomId/state/org.carpool.ical_lock/');
      final response = await _client.get(
        uri,
        headers: {'Authorization': 'Bearer $_accessToken'},
      );

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body) as Map<String, dynamic>;
        final lastSyncTs = data['last_sync_ts'] as int? ?? 0;
        final now = DateTime.now().millisecondsSinceEpoch;
        final windowMs = intervalMinutes * 60 * 1000;

        if (now - lastSyncTs < windowMs) {
          debugPrint('iCal feed for $roomId was recently synced ($lastSyncTs). Skipping redundant sync.');
          return false;
        }
      }
    } catch (e) {
      debugPrint('Error checking iCal lock state: $e');
    }
    return true;
  }

  Future<void> recordIcalFeedSynced(String roomId) async {
    if (_isOffline || !_isLoggedIn) return;

    try {
      final uri = Uri.parse('$_homeserver/_matrix/client/v3/rooms/$roomId/state/org.carpool.ical_lock/');
      await _client.put(
        uri,
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $_accessToken',
        },
        body: jsonEncode({
          'last_sync_ts': DateTime.now().millisecondsSinceEpoch,
          'device_id': _deviceId,
          'synced_by': _username,
        }),
      );
    } catch (e) {
      debugPrint('Error recording iCal feed sync state: $e');
    }
  }

  void toggleOfflineMode(bool offline) {
    final wasOffline = _isOffline;
    _isOffline = offline;
    if (wasOffline && !offline) {
      unawaited(flushPendingEvents());
    }
    notifyListeners();
  }

  // --- Circle & Room Operations ---
  Future<String> createCircle(String title, {String? icalFeedUrl}) async {
    String scheduleId = _nextUniqueId('room_');

    if (!_isOffline && _isLoggedIn) {
      final createUri = Uri.parse('$_homeserver/_matrix/client/v3/createRoom');
      final response = await _client.post(
        createUri,
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $_accessToken',
        },
        body: jsonEncode({
          'name': title,
          'preset': 'private_chat',
          'visibility': 'private',
          'initial_state': [
            {
              'type': 'm.room.encryption',
              'state_key': '',
              'content': {
                'algorithm': 'm.megolm.v1.aes-sha2',
              },
            },
          ],
        }),
      );

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        scheduleId = data['room_id'] as String;
      } else {
        final errJson = jsonDecode(response.body);
        throw Exception(errJson['error'] ?? 'Failed to create Matrix room (${response.statusCode})');
      }
    }

    final schedule = Schedule(
      scheduleId: scheduleId,
      title: title,
      icalFeedUrl: icalFeedUrl ?? '',
      latitude: 34.0415,
      longitude: -118.4520,
      addressText: 'Matrix Room Circle',
      homeserverUrl: _homeserver,
    );
    await dbService.insertSchedule(schedule);
    notifyListeners();
    return scheduleId;
  }

  String generateEmailInviteLink(String scheduleId, String circleTitle, String recipientEmail) {
    final cleanRoomId = Uri.encodeComponent(scheduleId);
    final joinLink = 'https://matrix.to/#/$cleanRoomId';
    final subject = Uri.encodeComponent('Join $circleTitle on Carpool Coordinator');
    final body = Uri.encodeComponent(
      'You have been invited to join the Carpool Coordinator circle "$circleTitle".\n\n'
      'Click the link below to join the encrypted Matrix room:\n$joinLink\n\n'
      'Homeserver: $_homeserver',
    );
    return 'mailto:$recipientEmail?subject=$subject&body=$body';
  }

  Future<void> inviteMember(String scheduleId, String matrixId) async {
    if (_isOffline || !_isLoggedIn) {
      notifyListeners();
      return;
    }

    final inviteUri = Uri.parse('$_homeserver/_matrix/client/v3/rooms/$scheduleId/invite');
    final response = await _client.post(
      inviteUri,
      headers: {
        'Content-Type': 'application/json',
        'Authorization': 'Bearer $_accessToken',
      },
      body: jsonEncode({'user_id': matrixId}),
    );

    if (response.statusCode != 200) {
      final errJson = jsonDecode(response.body);
      throw Exception(errJson['error'] ?? 'Failed to invite user to room (${response.statusCode})');
    }
    notifyListeners();
  }

  // --- Organization, Space & Group Chat Operations ---

  Future<Organization> createOrganization(String name, String icalFeedUrl) async {
    String spaceId = _nextUniqueId('org_');

    if (!_isOffline && _isLoggedIn) {
      final createUri = Uri.parse('$_homeserver/_matrix/client/v3/createRoom');
      final response = await _client.post(
        createUri,
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $_accessToken',
        },
        body: jsonEncode({
          'name': name,
          'preset': 'public_chat',
          'creation_content': {
            'type': 'm.space',
          },
          'initial_state': [
            {
              'type': 'org.carpool.organization',
              'state_key': '',
              'content': {
                'name': name,
                'ical_feed_url': icalFeedUrl,
                'is_carpool_org': true,
              },
            },
          ],
        }),
      );

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        spaceId = data['room_id'] as String;
      }
    }

    final org = Organization(
      orgId: spaceId,
      name: name,
      icalFeedUrl: icalFeedUrl,
      matrixSpaceId: spaceId,
      homeserverUrl: _homeserver,
    );

    await dbService.insertOrganization(org);

    // Also register schedule for the org's ical feed
    final schedule = Schedule(
      scheduleId: org.orgId,
      title: org.name,
      icalFeedUrl: org.icalFeedUrl,
      latitude: 34.0415,
      longitude: -118.4520,
      addressText: org.name,
      homeserverUrl: org.homeserverUrl,
    );
    await dbService.insertSchedule(schedule);

    notifyListeners();
    return org;
  }

  Future<CarpoolCircle> createCircleForOrg(String orgId, String circleName, String pickupAddress) async {
    String circleRoomId = _nextUniqueId('circle_');

    if (!_isOffline && _isLoggedIn) {
      final createUri = Uri.parse('$_homeserver/_matrix/client/v3/createRoom');
      final response = await _client.post(
        createUri,
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $_accessToken',
        },
        body: jsonEncode({
          'name': circleName,
          'preset': 'private_chat',
          'visibility': 'private',
          'initial_state': [
            {
              'type': 'm.room.encryption',
              'state_key': '',
              'content': {
                'algorithm': 'm.megolm.v1.aes-sha2',
              },
            },
          ],
        }),
      );

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        circleRoomId = data['room_id'] as String;

        // Link circle room as child of org space
        final linkUri = Uri.parse('$_homeserver/_matrix/client/v3/rooms/$orgId/state/m.space.child/$circleRoomId');
        await _client.put(
          linkUri,
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer $_accessToken',
          },
          body: jsonEncode({
            'via': [Uri.parse(_homeserver).host],
            'name': circleName,
            'pickup_address': pickupAddress,
          }),
        );
      }
    }

    final circle = CarpoolCircle(
      circleId: circleRoomId,
      orgId: orgId,
      name: circleName,
      matrixRoomId: circleRoomId,
      pickupAddress: pickupAddress,
    );

    await dbService.insertCarpoolCircle(circle);
    notifyListeners();
    return circle;
  }

  Future<void> sendChatMessage(String roomId, String content, String senderName) async {
    final msgId = _nextUniqueId('msg_');
    final chatMsg = ChatMessage(
      id: msgId,
      roomId: roomId,
      senderId: _username.isNotEmpty ? _username : 'user_local',
      senderName: senderName,
      content: content,
      timestamp: DateTime.now().millisecondsSinceEpoch,
    );

    await dbService.insertChatMessage(chatMsg);

    if (!_isOffline && _isLoggedIn) {
      final txnId = _nextUniqueId('m');
      final uri = Uri.parse('$_homeserver/_matrix/client/v3/rooms/$roomId/send/m.room.message/$txnId');

      await _client.put(
        uri,
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $_accessToken',
        },
        body: jsonEncode({
          'msgtype': 'm.text',
          'body': content,
        }),
      );
    }
    notifyListeners();
  }
}
