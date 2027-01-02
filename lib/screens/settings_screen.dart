import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../config/app_info.dart';
import '../models/models.dart';
import '../services/carpool_matrix_service.dart';
import '../services/database_service.dart';
import '../services/matrix_gateway.dart';
import '../services/matrix_session_service.dart';
import '../services/matrix_verification_service.dart';
import '../widgets/about_app_dialog.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final _familyNameController = TextEditingController();
  final _familyAddressController = TextEditingController();
  final _inviteFamilyUserController = TextEditingController();
  bool _inviteAsParent = true;

  final Set<String> _userRoles = {'Parent', 'Driver'};
  String _notificationSound = 'Default';
  String? _familyRoomId;
  String? _familySpaceId;
  bool _isLoading = true;

  List<FamilyMember> _familyMembers = [];

  // Controllers for adding family member
  final _memberNameController = TextEditingController();
  final _memberEmailController = TextEditingController();
  final _memberPhoneController = TextEditingController();
  final _memberEmergencyController = TextEditingController();
  final _memberMatrixIdController = TextEditingController();
  final _memberLicenseController = TextEditingController();
  final _memberMaxDetourController = TextEditingController(text: '15');
  bool _memberIsAdult = true;
  bool _memberCanDrive = false;
  bool _memberInsuranceAttestation = false;
  bool _memberLiabilityConfirmed = false;
  bool _memberSupportsBooster = true;

  StreamSubscription<SasVerificationSession>? _incomingVerificationSub;
  String? _openVerificationDialogSessionId;
  CarpoolMatrixService? _carpoolService;
  Timer? _carpoolRefreshDebounce;
  String? _loadedFamilyRoomId;

  @override
  void initState() {
    super.initState();
    _loadSettings();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _subscribeIncomingVerifications();
      _refreshDevicesSilently();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final carpool = Provider.of<CarpoolMatrixService>(context, listen: false);
    if (!identical(_carpoolService, carpool)) {
      _carpoolService?.removeListener(_onCarpoolChanged);
      _carpoolService = carpool;
      _carpoolService?.addListener(_onCarpoolChanged);
    }
  }

  void _onCarpoolChanged() {
    _carpoolRefreshDebounce?.cancel();
    _carpoolRefreshDebounce = Timer(const Duration(milliseconds: 150), () {
      if (!mounted) return;
      unawaited(
        _loadSettings(fromSync: true).catchError((Object e) {
          debugPrint('SettingsScreen sync refresh failed: $e');
        }),
      );
    });
  }

  @override
  void dispose() {
    _carpoolRefreshDebounce?.cancel();
    _carpoolService?.removeListener(_onCarpoolChanged);
    _incomingVerificationSub?.cancel();
    _familyNameController.dispose();
    _familyAddressController.dispose();
    _inviteFamilyUserController.dispose();
    _memberNameController.dispose();
    _memberEmailController.dispose();
    _memberPhoneController.dispose();
    _memberEmergencyController.dispose();
    _memberMatrixIdController.dispose();
    _memberLicenseController.dispose();
    _memberMaxDetourController.dispose();
    super.dispose();
  }

  void _showErrorSnackBar(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  void _subscribeIncomingVerifications() {
    final verification =
        Provider.of<MatrixVerificationService>(context, listen: false);
    _incomingVerificationSub =
        verification.incomingVerifications.listen((session) {
      if (!mounted) return;
      if (_openVerificationDialogSessionId == session.sessionId) return;
      _openSasVerificationDialog(verification, session);
    });
  }

  Future<void> _refreshDevicesSilently() async {
    final session = Provider.of<MatrixSessionService>(context, listen: false);
    if (!session.isLoggedIn) return;
    final verification =
        Provider.of<MatrixVerificationService>(context, listen: false);
    try {
      await verification.refreshDevices();
    } catch (e) {
      debugPrint('Error refreshing devices on settings load: $e');
    }
  }

  Future<void> _loadSettings({bool fromSync = false}) async {
    final db = Provider.of<DatabaseService>(context, listen: false);
    final session = Provider.of<MatrixSessionService>(context, listen: false);
    final carpool = Provider.of<CarpoolMatrixService>(context, listen: false);

    String? familyRoomId = carpool.activeFamilyRoomId;
    Family? family;
    if (familyRoomId != null && familyRoomId.isNotEmpty) {
      family = await db.getFamily(familyRoomId);
    }
    if (family == null) {
      final families = await db.getAllFamilies();
      if (families.isNotEmpty) {
        family = families.first;
        familyRoomId = family.familyRoomId;
      }
    }

    final familyChanged = familyRoomId != _loadedFamilyRoomId;
    _familyRoomId = familyRoomId;
    _loadedFamilyRoomId = familyRoomId;
    _familySpaceId = carpool.activeFamilySpaceId;

    if (!fromSync || familyChanged) {
      if (family != null) {
        _familyNameController.text = family.familyName;
        _familyAddressController.text = family.addressText;
      } else {
        final shortName = session.userId.isNotEmpty
            ? session.userId.replaceAll('@', '').split(':').first
            : 'My';
        _familyNameController.text = 'The $shortName Family';
        _familyAddressController.text = '';
      }
    }

    final sound = await db.getSetting('notification_sound');
    if (sound != null) {
      _notificationSound = sound;
    } else if (session.notificationSound.isNotEmpty) {
      _notificationSound = session.notificationSound;
    }

    await _loadFamilyMembers();

    if (mounted) {
      setState(() => _isLoading = false);
    }
  }

  void _toggleRole(String role) {
    setState(() {
      if (_userRoles.contains(role)) {
        if (_userRoles.length > 1) _userRoles.remove(role);
      } else {
        _userRoles.add(role);
      }
    });
  }

  Future<void> _loadFamilyMembers() async {
    final db = Provider.of<DatabaseService>(context, listen: false);
    final members = _familyRoomId != null && _familyRoomId!.isNotEmpty
        ? await db.getFamilyMembers(_familyRoomId!)
        : await db.getAllFamilyMembers();
    if (mounted) {
      setState(() {
        _familyMembers = members;
      });
    }
  }

  Future<Family> _ensureFamilySpace(CarpoolMatrixService carpool) async {
    final desiredName = _familyNameController.text.trim().isNotEmpty
        ? _familyNameController.text.trim()
        : 'My Family';
    final family = await carpool.createOrGetFamilySpace(desiredName);
    _familyRoomId = family.familyRoomId;
    _familySpaceId = carpool.activeFamilySpaceId;
    return family;
  }

  Future<void> _handleCreateOrSyncFamilySpace() async {
    final carpool = Provider.of<CarpoolMatrixService>(context, listen: false);
    try {
      final family = await _ensureFamilySpace(carpool);
      await _loadFamilyMembers();
      if (mounted) {
        setState(() {});
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Family Space ready (${family.familyName}: ${family.familyRoomId})',
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not create Family Space: $e')),
        );
      }
    }
  }

  Future<void> _handleInviteFamilyMember() async {
    final targetUserId = _inviteFamilyUserController.text.trim();
    if (targetUserId.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Enter a Matrix User ID to invite.')),
      );
      return;
    }

    final carpool = Provider.of<CarpoolMatrixService>(context, listen: false);
    try {
      if (_familySpaceId == null ||
          _familySpaceId!.isEmpty ||
          _familyRoomId == null ||
          _familyRoomId!.isEmpty) {
        await _ensureFamilySpace(carpool);
      }
      await carpool.inviteFamilyMember(
        familySpaceId: _familySpaceId!,
        familyRoomId: _familyRoomId!,
        userId: targetUserId,
        isParent: _inviteAsParent,
      );
      _inviteFamilyUserController.clear();
      if (mounted) {
        setState(() {});
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Invited $targetUserId as ${_inviteAsParent ? 'Parent (PL 100)' : 'Child (PL 0)'}.',
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Family invite failed: $e')),
        );
      }
    }
  }

  Future<void> _handleAddFamilyMember() async {
    final name = _memberNameController.text.trim();
    if (name.isEmpty) return;

    final db = Provider.of<DatabaseService>(context, listen: false);
    final carpool = Provider.of<CarpoolMatrixService>(context, listen: false);

    try {
      Family? family = _familyRoomId != null && _familyRoomId!.isNotEmpty
          ? await db.getFamily(_familyRoomId!)
          : null;
      family ??= await _ensureFamilySpace(carpool);
      final familyRoomId = family.familyRoomId;

      final member = FamilyMember(
        memberId: 'member_${DateTime.now().millisecondsSinceEpoch}',
        familyRoomId: familyRoomId,
        name: name,
        role: _memberIsAdult ? 'parent' : 'child',
        isAdult: _memberIsAdult,
        canDrive: _memberCanDrive,
        memberMatrixId: _memberMatrixIdController.text.trim(),
        email: _memberEmailController.text.trim(),
        phone: _memberPhoneController.text.trim(),
        emergencyContact: _memberEmergencyController.text.trim(),
        licenseNumber: _memberLicenseController.text.trim(),
        insuranceAttestation: _memberInsuranceAttestation,
        liabilityConfirmed: _memberLiabilityConfirmed,
        maxDetourMinutes:
            int.tryParse(_memberMaxDetourController.text.trim()) ?? 15,
        supportsBoosterSeats: _memberSupportsBooster,
      );

      final existingMembers = await db.getFamilyMembers(familyRoomId);
      await carpool.saveFamilyProfile(family, [...existingMembers, member]);

      _memberNameController.clear();
      _memberEmailController.clear();
      _memberPhoneController.clear();
      _memberEmergencyController.clear();
      _memberMatrixIdController.clear();

      await _loadFamilyMembers();

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Added $name to Family!')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to add family member: $e')),
        );
      }
    }
  }

  Future<void> _saveFamilyDetails() async {
    final db = Provider.of<DatabaseService>(context, listen: false);
    final session = Provider.of<MatrixSessionService>(context, listen: false);
    final carpool = Provider.of<CarpoolMatrixService>(context, listen: false);

    final name = _familyNameController.text.trim();
    if (name.isEmpty) return;

    try {
      Family? existingFamily =
          _familyRoomId != null && _familyRoomId!.isNotEmpty
              ? await db.getFamily(_familyRoomId!)
              : null;
      existingFamily ??= await _ensureFamilySpace(carpool);
      final familyRoomId = existingFamily.familyRoomId;

      final updatedFamily = Family(
        familyRoomId: familyRoomId,
        familyName: name,
        latitude: existingFamily.latitude,
        longitude: existingFamily.longitude,
        addressText: _familyAddressController.text.trim(),
        lastUpdated: DateTime.now().millisecondsSinceEpoch,
      );
      final members = await db.getFamilyMembers(familyRoomId);
      await carpool.saveFamilyProfile(updatedFamily, members);

      await session.saveUserPreferences(notificationSound: _notificationSound);
      await _loadFamilyMembers();

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Family details and settings saved to database!'),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to save family details: $e')),
        );
      }
    }
  }

  Future<void> _startOutgoingEmojiVerification(
    MatrixVerificationService verification, {
    String? targetDeviceId,
  }) async {
    try {
      final session = await verification.startEmojiVerification(
        targetDeviceId: targetDeviceId,
      );
      if (!mounted) return;
      await _openSasVerificationDialog(verification, session);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to start emoji verification: $e')),
        );
      }
    }
  }

  Future<void> _openSasVerificationDialog(
    MatrixVerificationService verification,
    SasVerificationSession initialSession,
  ) async {
    _openVerificationDialogSessionId = initialSession.sessionId;
    try {
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (dialogCtx) => _SasVerificationDialog(
          verificationService: verification,
          initialSession: initialSession,
        ),
      );
    } finally {
      if (_openVerificationDialogSessionId == initialSession.sessionId) {
        _openVerificationDialogSessionId = null;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final session = Provider.of<MatrixSessionService>(context);
    final verification = Provider.of<MatrixVerificationService>(context);

    if (_isLoading) {
      return const Center(child: CircularProgressIndicator());
    }

    final activeSas = verification.activeVerification;
    final hasPendingSas = activeSas != null &&
        activeSas.state != SasVerificationState.done &&
        activeSas.state != SasVerificationState.canceled;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(16.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '1. System Configuration',
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16.0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Signed in as: ${session.userId}',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  Text(
                    'Homeserver: ${session.homeserver}',
                    style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
                  ),
                  if (session.deviceId.isNotEmpty)
                    Text(
                      'Current Device ID: ${session.deviceId}',
                      style: TextStyle(
                        color: theme.colorScheme.onSurfaceVariant,
                        fontSize: 12,
                      ),
                    ),
                  const Divider(height: 24),

                  Text('Theme', style: theme.textTheme.labelLarge),
                  const SizedBox(height: 8),
                  SegmentedButton<String>(
                    segments: const [
                      ButtonSegment(
                        value: 'light',
                        label: Text('Light'),
                        icon: Icon(Icons.light_mode, size: 16),
                      ),
                      ButtonSegment(
                        value: 'dark',
                        label: Text('Dark'),
                        icon: Icon(Icons.dark_mode, size: 16),
                      ),
                    ],
                    selected: {session.themeMode == 'dark' ? 'dark' : 'light'},
                    onSelectionChanged: (val) async {
                      try {
                        await session.saveUserPreferences(themeMode: val.first);
                      } catch (e) {
                        _showErrorSnackBar('Failed to save theme: $e');
                      }
                    },
                  ),
                  const SizedBox(height: 16),

                  Text('Notification Sound', style: theme.textTheme.labelLarge),
                  const SizedBox(height: 8),
                  SegmentedButton<String>(
                    segments: const [
                      ButtonSegment(value: 'Default', label: Text('Default')),
                      ButtonSegment(value: 'Chime', label: Text('Chime')),
                      ButtonSegment(value: 'Mute', label: Text('Mute')),
                    ],
                    selected: {
                      const {'Default', 'Chime', 'Mute'}
                              .contains(session.notificationSound)
                          ? session.notificationSound
                          : _notificationSound,
                    },
                    onSelectionChanged: (val) async {
                      setState(() => _notificationSound = val.first);
                      try {
                        await session.saveUserPreferences(
                          notificationSound: val.first,
                        );
                      } catch (e) {
                        _showErrorSnackBar(
                          'Failed to save notification sound: $e',
                        );
                      }
                    },
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Theme and notification sound sync via Matrix account data (org.carpool.user_settings).',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),

          Text(
            '2. Matrix Device Verification & Trust',
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),

          // Key Backup status card
          Card(
            margin: const EdgeInsets.only(bottom: 12),
            child: ListTile(
              leading: Icon(
                verification.isKeyBackupEnabled
                    ? Icons.cloud_done_outlined
                    : Icons.cloud_off_outlined,
                color: verification.isKeyBackupEnabled
                    ? Colors.green
                    : Colors.orange,
              ),
              title: Text(
                verification.isKeyBackupEnabled
                    ? 'Key Backup: Enabled'
                    : 'Key Backup: Not Enabled',
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
              subtitle: Text(
                verification.isKeyBackupEnabled
                    ? 'Encrypted room keys are backed up on the homeserver and restored when unlocked.'
                    : 'Enter your recovery key to unlock Secret Storage and restore encrypted room key backup.',
                style: const TextStyle(fontSize: 12),
              ),
            ),
          ),

          if (hasPendingSas)
            Container(
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: theme.colorScheme.primaryContainer.withValues(alpha: 0.4),
                border: Border.all(color: theme.colorScheme.primary),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                children: [
                  Icon(Icons.emoji_emotions_outlined,
                      color: theme.colorScheme.primary),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      activeSas.isIncoming
                          ? 'Incoming emoji verification from ${activeSas.userId}'
                          : 'Emoji verification in progress with ${activeSas.userId}',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                  TextButton(
                    onPressed: () =>
                        _openSasVerificationDialog(verification, activeSas),
                    child: const Text('Open'),
                  ),
                ],
              ),
            ),

          if (!verification.isCurrentDeviceVerified)
            Container(
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: Colors.amber.withValues(alpha: 0.12),
                border: Border.all(color: Colors.amber.shade700),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.shield_outlined,
                          color: Colors.amber.shade800, size: 22),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Current Session is Unverified',
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            color: Colors.amber.shade900,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'Sensitive PII grants and Active Route GPS rooms require verified devices. Verify with your Recovery Key / Passphrase or SAS emoji verification.',
                    style: TextStyle(fontSize: 13),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      ElevatedButton.icon(
                        onPressed: () =>
                            _showSecurityKeyVerificationDialog(verification),
                        icon: const Icon(Icons.vpn_key, size: 16),
                        label: const Text('Verify with Security Key'),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.amber.shade800,
                          foregroundColor: Colors.white,
                        ),
                      ),
                      OutlinedButton.icon(
                        onPressed: () =>
                            _startOutgoingEmojiVerification(verification),
                        icon: const Icon(Icons.emoji_emotions_outlined, size: 16),
                        label: const Text('Verify with Emoji (SAS)'),
                      ),
                    ],
                  ),
                ],
              ),
            ),

          Card(
            child: Padding(
              padding: const EdgeInsets.all(16.0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'Registered Sessions (${verification.devices.length})',
                        style: theme.textTheme.labelLarge,
                      ),
                      IconButton(
                        icon: const Icon(Icons.refresh, size: 20),
                        onPressed: () async {
                          try {
                            await verification.refreshDevices();
                          } catch (e) {
                            _showErrorSnackBar('Failed to refresh devices: $e');
                          }
                        },
                        tooltip: 'Refresh Device List',
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  if (verification.devices.isEmpty)
                    const Text('No registered devices found.')
                  else
                    ...verification.devices.map((device) {
                      final isCurrent =
                          device.deviceId == session.deviceId || device.isCurrent;
                      Color statusColor = Colors.orange;
                      if (device.verificationStatus == 'Verified') {
                        statusColor = Colors.green;
                      }
                      if (device.verificationStatus == 'Blocked') {
                        statusColor = Colors.red;
                      }

                      return Container(
                        margin: const EdgeInsets.only(bottom: 10),
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          border: Border.all(
                            color: isCurrent
                                ? theme.colorScheme.primary.withValues(alpha: 0.5)
                                : theme.colorScheme.outlineVariant,
                            width: isCurrent ? 1.5 : 1.0,
                          ),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Padding(
                              padding: const EdgeInsets.only(top: 2.0),
                              child: Icon(
                                device.verificationStatus == 'Verified'
                                    ? Icons.verified_user
                                    : (device.verificationStatus == 'Blocked'
                                        ? Icons.block
                                        : Icons.gpp_maybe),
                                color: statusColor,
                                size: 22,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Flexible(
                                        child: Text(
                                          device.displayName,
                                          style: const TextStyle(
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ),
                                      if (isCurrent) ...[
                                        const SizedBox(width: 6),
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 6,
                                            vertical: 2,
                                          ),
                                          decoration: BoxDecoration(
                                            color: theme
                                                .colorScheme.primaryContainer,
                                            borderRadius:
                                                BorderRadius.circular(4),
                                          ),
                                          child: Text(
                                            'This Device',
                                            style: TextStyle(
                                              fontSize: 10,
                                              fontWeight: FontWeight.bold,
                                              color: theme.colorScheme
                                                  .onPrimaryContainer,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    'ID: ${device.deviceId} • Status: ${device.verificationStatus}',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color:
                                          theme.colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                  if (device.lastSeenIp.isNotEmpty ||
                                      device.lastSeenTs > 0) ...[
                                    const SizedBox(height: 2),
                                    Text(
                                      _formatLastSeen(device),
                                      style: TextStyle(
                                        fontSize: 11,
                                        color:
                                            theme.colorScheme.onSurfaceVariant,
                                      ),
                                    ),
                                  ],
                                  const SizedBox(height: 2),
                                  Text(
                                    'Fingerprint: ${device.fingerprint.isNotEmpty ? device.fingerprint : 'Not published'}',
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontFamily: 'monospace',
                                      color:
                                          theme.colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            PopupMenuButton<String>(
                              onSelected: (val) {
                                switch (val) {
                                  case 'verify_key':
                                    _showSecurityKeyVerificationDialog(
                                      verification,
                                    );
                                    break;
                                  case 'verify_emoji':
                                    _startOutgoingEmojiVerification(
                                      verification,
                                      targetDeviceId:
                                          isCurrent ? null : device.deviceId,
                                    );
                                    break;
                                  case 'view_fingerprint':
                                    _showFingerprintDialog(device);
                                    break;
                                  case 'rename':
                                    _showRenameDeviceDialog(
                                      verification,
                                      device,
                                    );
                                    break;
                                  case 'block':
                                    unawaited(
                                      verification
                                          .blockDevice(device.deviceId, true)
                                          .catchError((Object e) {
                                        _showErrorSnackBar(
                                          'Failed to block device: $e',
                                        );
                                      }),
                                    );
                                    break;
                                  case 'unblock':
                                    unawaited(
                                      verification
                                          .blockDevice(device.deviceId, false)
                                          .catchError((Object e) {
                                        _showErrorSnackBar(
                                          'Failed to unblock device: $e',
                                        );
                                      }),
                                    );
                                    break;
                                  case 'delete':
                                    _showDeleteDeviceConfirmationDialog(
                                      verification,
                                      device,
                                      isCurrent,
                                    );
                                    break;
                                }
                              },
                              itemBuilder: (ctx) => [
                                if (isCurrent &&
                                    device.verificationStatus != 'Verified')
                                  const PopupMenuItem(
                                    value: 'verify_key',
                                    child: Row(
                                      children: [
                                        Icon(Icons.vpn_key, size: 18),
                                        SizedBox(width: 8),
                                        Expanded(
                                          child:
                                              Text('Verify with Security Key'),
                                        ),
                                      ],
                                    ),
                                  ),
                                if (device.verificationStatus != 'Verified')
                                  const PopupMenuItem(
                                    value: 'verify_emoji',
                                    child: Row(
                                      children: [
                                        Icon(Icons.emoji_emotions_outlined,
                                            size: 18),
                                        SizedBox(width: 8),
                                        Expanded(
                                          child:
                                              Text('Verify with Emoji (SAS)'),
                                        ),
                                      ],
                                    ),
                                  ),
                                const PopupMenuItem(
                                  value: 'view_fingerprint',
                                  child: Row(
                                    children: [
                                      Icon(Icons.fingerprint, size: 18),
                                      SizedBox(width: 8),
                                      Expanded(
                                        child: Text('View Fingerprint'),
                                      ),
                                    ],
                                  ),
                                ),
                                const PopupMenuItem(
                                  value: 'rename',
                                  child: Row(
                                    children: [
                                      Icon(Icons.edit, size: 18),
                                      SizedBox(width: 8),
                                      Expanded(child: Text('Rename Session')),
                                    ],
                                  ),
                                ),
                                if (device.verificationStatus == 'Blocked')
                                  const PopupMenuItem(
                                    value: 'unblock',
                                    child: Row(
                                      children: [
                                        Icon(Icons.check_circle_outline,
                                            size: 18, color: Colors.green),
                                        SizedBox(width: 8),
                                        Expanded(child: Text('Unblock Device')),
                                      ],
                                    ),
                                  )
                                else
                                  const PopupMenuItem(
                                    value: 'block',
                                    child: Row(
                                      children: [
                                        Icon(Icons.block,
                                            size: 18, color: Colors.red),
                                        SizedBox(width: 8),
                                        Expanded(child: Text('Block Device')),
                                      ],
                                    ),
                                  ),
                                PopupMenuItem(
                                  value: 'delete',
                                  child: Row(
                                    children: [
                                      const Icon(Icons.delete_outline,
                                          size: 18, color: Colors.red),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Text(
                                          isCurrent
                                              ? 'Sign Out This Device'
                                              : 'Log Out Device',
                                          style: const TextStyle(
                                            color: Colors.red,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                              icon: const Icon(Icons.more_vert, size: 20),
                            ),
                          ],
                        ),
                      );
                    }),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),

          Text(
            '3. Profile Configuration',
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16.0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('My Roles (Multi-Select)',
                      style: theme.textTheme.labelLarge),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    children: ['Parent', 'Driver', 'Participant'].map((role) {
                      final selected = _userRoles.contains(role);
                      return FilterChip(
                        selected: selected,
                        label: Text(role),
                        onSelected: (_) => _toggleRole(role),
                      );
                    }).toList(),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),

          Text(
            '4. Family Group Configuration',
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16.0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_familySpaceId != null && _familySpaceId!.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text(
                        'Family Space: $_familySpaceId',
                        style: TextStyle(
                          fontSize: 12,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  if (_familyRoomId != null && _familyRoomId!.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Text(
                        'Family Room: $_familyRoomId',
                        style: TextStyle(
                          fontSize: 12,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  TextField(
                    controller: _familyNameController,
                    decoration: const InputDecoration(
                      labelText: 'Family Name',
                      border: OutlineInputBorder(),
                      prefixIcon: Icon(Icons.home),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _familyAddressController,
                    decoration: const InputDecoration(
                      labelText: 'Home Address',
                      border: OutlineInputBorder(),
                      prefixIcon: Icon(Icons.location_on),
                    ),
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: _saveFamilyDetails,
                      icon: const Icon(Icons.save),
                      label: const Text('Save Family Details'),
                    ),
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: _handleCreateOrSyncFamilySpace,
                      icon: const Icon(Icons.workspaces_outline),
                      label: const Text('Create / Sync Family Space'),
                    ),
                  ),
                  const Divider(height: 24),
                  Text(
                    'Invite Parent or Child to Family Space',
                    style: theme.textTheme.labelLarge,
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _inviteFamilyUserController,
                    decoration: const InputDecoration(
                      labelText: 'Member Matrix ID (@user:server)',
                      border: OutlineInputBorder(),
                      prefixIcon: Icon(Icons.person_add_alt),
                    ),
                  ),
                  const SizedBox(height: 8),
                  SegmentedButton<bool>(
                    segments: const [
                      ButtonSegment(
                        value: true,
                        label: Text('Parent (PL 100)'),
                      ),
                      ButtonSegment(
                        value: false,
                        label: Text('Child (PL 0)'),
                      ),
                    ],
                    selected: {_inviteAsParent},
                    onSelectionChanged: (val) {
                      setState(() => _inviteAsParent = val.first);
                    },
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      onPressed: _handleInviteFamilyMember,
                      icon: const Icon(Icons.send),
                      label: const Text('Invite to Family'),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),

          Text(
            '5. Family Member Profiles (Adults, Children, Drivers)',
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16.0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_familyMembers.isNotEmpty) ...[
                    Text(
                      'Registered Family Members (${_familyMembers.length})',
                      style: theme.textTheme.labelLarge,
                    ),
                    const SizedBox(height: 8),
                    ..._familyMembers.map(
                      (m) => ListTile(
                        leading: CircleAvatar(
                          child: Text(
                            m.name.isNotEmpty ? m.name[0].toUpperCase() : '?',
                          ),
                        ),
                        title: Text(m.name),
                        subtitle: Text(
                          '${m.isAdult ? "Adult" : "Child"} • ${m.canDrive ? "Can Drive" : "Rider"}'
                          '${m.email.isNotEmpty ? " • ${m.email}" : ""}'
                          '${m.phone.isNotEmpty ? " • ${m.phone}" : ""}',
                        ),
                        trailing: IconButton(
                          icon: const Icon(Icons.delete, color: Colors.red),
                          onPressed: () async {
                            final db = Provider.of<DatabaseService>(
                              context,
                              listen: false,
                            );
                            final carpool = Provider.of<CarpoolMatrixService>(
                              context,
                              listen: false,
                            );
                            try {
                              await db.deleteFamilyMember(m.memberId);
                              final fam = await db.getFamily(m.familyRoomId);
                              if (fam != null) {
                                final remaining =
                                    await db.getFamilyMembers(m.familyRoomId);
                                await carpool.saveFamilyProfile(fam, remaining);
                              }
                              await _loadFamilyMembers();
                            } catch (e) {
                              _showErrorSnackBar(
                                'Failed to remove family member: $e',
                              );
                            }
                          },
                        ),
                      ),
                    ),
                    const Divider(height: 24),
                  ],

                  Text('Add Family Member Profile',
                      style: theme.textTheme.labelLarge),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _memberNameController,
                    decoration: const InputDecoration(
                      labelText: 'Full Name',
                      border: OutlineInputBorder(),
                      prefixIcon: Icon(Icons.person),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: CheckboxListTile(
                          title: const Text('Adult Member'),
                          value: _memberIsAdult,
                          onChanged: (val) =>
                              setState(() => _memberIsAdult = val ?? true),
                        ),
                      ),
                      Expanded(
                        child: CheckboxListTile(
                          title: const Text('Can Drive'),
                          value: _memberCanDrive,
                          onChanged: (val) =>
                              setState(() => _memberCanDrive = val ?? false),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _memberEmailController,
                    decoration: const InputDecoration(
                      labelText: 'Email Address (Optional)',
                      border: OutlineInputBorder(),
                      prefixIcon: Icon(Icons.email),
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _memberPhoneController,
                    decoration: const InputDecoration(
                      labelText: 'Cell Phone Number (Optional)',
                      border: OutlineInputBorder(),
                      prefixIcon: Icon(Icons.phone),
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _memberEmergencyController,
                    decoration: const InputDecoration(
                      labelText: 'Emergency Contact Info (Optional)',
                      border: OutlineInputBorder(),
                      prefixIcon: Icon(Icons.contact_phone),
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _memberMatrixIdController,
                    decoration: const InputDecoration(
                      labelText: 'Private Matrix ID (Optional)',
                      border: OutlineInputBorder(),
                      prefixIcon: Icon(Icons.security),
                    ),
                  ),
                  if (_memberCanDrive) ...[
                    const SizedBox(height: 12),
                    const Text(
                      'Driver Credentials & Preferences (Optional, US-210 & US-208)',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: _memberLicenseController,
                      decoration: const InputDecoration(
                        labelText: 'Driver License Number (Optional)',
                        border: OutlineInputBorder(),
                        prefixIcon: Icon(Icons.card_membership),
                      ),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: _memberMaxDetourController,
                      decoration: const InputDecoration(
                        labelText: 'Max Detour Threshold (Minutes)',
                        border: OutlineInputBorder(),
                        prefixIcon: Icon(Icons.timer),
                      ),
                      keyboardType: TextInputType.number,
                    ),
                    const SizedBox(height: 8),
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text(
                        'Active Vehicle Insurance Attestation (Optional)',
                      ),
                      value: _memberInsuranceAttestation,
                      onChanged: (val) => setState(
                        () => _memberInsuranceAttestation = val ?? false,
                      ),
                    ),
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text(
                        'Annual Liability Terms Confirmed (Optional)',
                      ),
                      value: _memberLiabilityConfirmed,
                      onChanged: (val) => setState(
                        () => _memberLiabilityConfirmed = val ?? false,
                      ),
                    ),
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text(
                        'Vehicle Supports Booster Seats (US-211)',
                      ),
                      value: _memberSupportsBooster,
                      onChanged: (val) => setState(
                        () => _memberSupportsBooster = val ?? true,
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      onPressed: _handleAddFamilyMember,
                      icon: const Icon(Icons.person_add),
                      label: const Text('Add Member to Family'),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 24),

          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: () => _showLogoutConfirmationDialog(session),
              icon: const Icon(Icons.logout),
              label: const Text('Logout Session'),
              style: OutlinedButton.styleFrom(
                foregroundColor: Colors.red,
                side: const BorderSide(color: Colors.red),
              ),
            ),
          ),
          const SizedBox(height: 16),

          Text(
            '6. About Application',
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          Card(
            child: ListTile(
              leading: const Icon(Icons.info_outline),
              title: const Text('About Carpool Coordinator'),
              subtitle:
                  const Text('Version ${AppInfo.appVersion} (${AppInfo.gitTag})'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => showAboutAppDialog(context),
            ),
          ),
        ],
      ),
    );
  }

  String _formatLastSeen(MatrixDevice device) {
    final parts = <String>[];
    if (device.lastSeenIp.isNotEmpty) {
      parts.add(device.lastSeenIp);
    }
    if (device.lastSeenTs > 0) {
      final dt = DateTime.fromMillisecondsSinceEpoch(device.lastSeenTs);
      parts.add(DateFormat('MMM d, y, h:mm a').format(dt));
    }
    return 'Last seen: ${parts.join(' • ')}';
  }

  Future<void> _showSecurityKeyVerificationDialog(
    MatrixVerificationService verification,
  ) async {
    final success = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) =>
          _SecurityKeyVerificationDialog(verificationService: verification),
    );
    if (success == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Session verified successfully!'),
          backgroundColor: Colors.green,
        ),
      );
    }
  }

  void _showFingerprintDialog(MatrixDevice device) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.fingerprint, color: Colors.blue),
            SizedBox(width: 8),
            Text('Cryptographic Fingerprint'),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Device: ${device.displayName}',
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            Text(
              'Device ID: ${device.deviceId}',
              style: const TextStyle(fontSize: 12),
            ),
            const SizedBox(height: 12),
            const Text(
              'Ed25519 Identity Key Fingerprint:',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 6),
            Container(
              padding: const EdgeInsets.all(10),
              width: double.infinity,
              decoration: BoxDecoration(
                color: Theme.of(context)
                    .colorScheme
                    .surfaceContainerHighest
                    .withValues(alpha: 0.5),
                borderRadius: BorderRadius.circular(6),
              ),
              child: SelectableText(
                device.fingerprint.isNotEmpty
                    ? device.fingerprint
                    : 'Not published',
                style: const TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 13,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Future<void> _showRenameDeviceDialog(
    MatrixVerificationService verification,
    MatrixDevice device,
  ) async {
    await showDialog<void>(
      context: context,
      builder: (_) => _RenameDeviceDialog(
        verification: verification,
        device: device,
      ),
    );
  }

  void _showLogoutConfirmationDialog(MatrixSessionService session) {
    showDialog(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: const Text('Logout & Clear Local Cache'),
        content: const Text(
          'Logging out will wipe all locally cached SQLite data and encryption keys on this device. '
          'Your theme, notification preferences, family profile, organizations, '
          'circles, signups, chat, attendance, and announcements restore from Matrix on next login.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
            ),
            onPressed: () async {
              Navigator.of(dialogCtx).pop();
              try {
                await session.logout();
              } catch (e) {
                _showErrorSnackBar('Logout warning: $e');
              }
            },
            child: const Text('Logout & Clear'),
          ),
        ],
      ),
    );
  }

  void _showDeleteDeviceConfirmationDialog(
    MatrixVerificationService verification,
    MatrixDevice device,
    bool isCurrent,
  ) {
    showDialog(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: Text(isCurrent ? 'Sign Out This Device' : 'Log Out Device'),
        content: Text(
          isCurrent
              ? 'Are you sure you want to sign out this device? You will need to log in again.'
              : 'Are you sure you want to log out session "${device.displayName}"?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
            ),
            onPressed: () async {
              Navigator.of(dialogCtx).pop();
              try {
                await verification.deleteDevice(device.deviceId);
              } catch (e) {
                _showErrorSnackBar('Failed to remove device: $e');
              }
            },
            child: const Text('Confirm'),
          ),
        ],
      ),
    );
  }
}

class _SecurityKeyVerificationDialog extends StatefulWidget {
  final MatrixVerificationService verificationService;

  const _SecurityKeyVerificationDialog({required this.verificationService});

  @override
  State<_SecurityKeyVerificationDialog> createState() =>
      _SecurityKeyVerificationDialogState();
}

class _SecurityKeyVerificationDialogState
    extends State<_SecurityKeyVerificationDialog> {
  late final TextEditingController _keyController;
  bool _obscureText = true;
  bool _isVerifying = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _keyController = TextEditingController();
  }

  @override
  void dispose() {
    _keyController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final input = _keyController.text.trim();
    if (input.isEmpty) {
      setState(() => _errorMessage = 'Security Key cannot be empty');
      return;
    }

    setState(() {
      _isVerifying = true;
      _errorMessage = null;
    });

    try {
      await widget.verificationService.verifyWithRecoveryKeyOrPassphrase(input);
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isVerifying = false;
        _errorMessage = e
            .toString()
            .replaceAll('Exception: ', '')
            .replaceAll('FormatException: ', '')
            .replaceAll('Bad state: ', '');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Row(
        children: [
          Icon(Icons.vpn_key, color: Colors.blue),
          SizedBox(width: 8),
          Expanded(child: Text('Verify Session')),
        ],
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Enter your Matrix Recovery Key (Base58, e.g. from Element: "Es...") or Recovery Passphrase to unlock Secret Storage, restore Key Backup, and verify this session.',
              style: TextStyle(fontSize: 13),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _keyController,
              obscureText: _obscureText,
              autofocus: true,
              decoration: InputDecoration(
                labelText: 'Security Key',
                hintText: 'Es12 3456 ... or passphrase',
                helperText:
                    'Enter your recovery key or recovery passphrase to restore key backup.',
                helperMaxLines: 2,
                border: const OutlineInputBorder(),
                prefixIcon: const Icon(Icons.lock_reset),
                suffixIcon: IconButton(
                  icon: Icon(
                    _obscureText ? Icons.visibility : Icons.visibility_off,
                  ),
                  onPressed: () {
                    setState(() => _obscureText = !_obscureText);
                  },
                ),
                errorText: _errorMessage,
              ),
              onSubmitted: (_) {
                if (!_isVerifying) _submit();
              },
            ),
            const SizedBox(height: 8),
            Text(
              'Tip: In Element or Cinny, find your recovery key in Settings > Security & Privacy > Recovery Key.',
              style: TextStyle(
                fontSize: 11,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _isVerifying ? null : () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          onPressed: _isVerifying ? null : _submit,
          child: _isVerifying
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('Verify Session'),
        ),
      ],
    );
  }
}

class _SasVerificationDialog extends StatefulWidget {
  final MatrixVerificationService verificationService;
  final SasVerificationSession initialSession;

  const _SasVerificationDialog({
    required this.verificationService,
    required this.initialSession,
  });

  @override
  State<_SasVerificationDialog> createState() => _SasVerificationDialogState();
}

class _SasVerificationDialogState extends State<_SasVerificationDialog> {
  late SasVerificationSession _session;
  StreamSubscription<SasVerificationSession>? _updatesSub;
  bool _isBusy = false;

  @override
  void initState() {
    super.initState();
    _session = widget.initialSession;
    _updatesSub = widget.verificationService.verificationUpdates.listen((s) {
      if (!mounted || s.sessionId != _session.sessionId) return;
      setState(() => _session = s);
    });
  }

  @override
  void dispose() {
    _updatesSub?.cancel();
    super.dispose();
  }

  Future<void> _confirm() async {
    setState(() => _isBusy = true);
    try {
      await widget.verificationService.confirmEmojiMatch(_session);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Verification failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Future<void> _cancel() async {
    setState(() => _isBusy = true);
    try {
      await widget.verificationService.cancelVerification(_session);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to cancel verification: $e')),
        );
      }
    } finally {
      if (mounted) Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final subtitle = _session.isIncoming
        ? 'Incoming verification from ${_session.userId}${_session.deviceId != null ? ' (${_session.deviceId})' : ''}'
        : 'Verifying with ${_session.userId}${_session.deviceId != null ? ' (${_session.deviceId})' : ''}';

    return AlertDialog(
      title: const Row(
        children: [
          Icon(Icons.emoji_emotions_outlined, color: Colors.blue),
          SizedBox(width: 8),
          Expanded(child: Text('Emoji Verification (SAS)')),
        ],
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              subtitle,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 16),
            if (_session.state == SasVerificationState.waitingAccept)
              const Row(
                children: [
                  SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  SizedBox(width: 12),
                  Expanded(
                    child: Text('Waiting for the other device to accept...'),
                  ),
                ],
              )
            else if (_session.state == SasVerificationState.askAccept)
              const Text(
                'Accept this verification request to compare matching emojis on both devices.',
              )
            else if (_session.state == SasVerificationState.waitingSas)
              const Row(
                children: [
                  SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  SizedBox(width: 12),
                  Expanded(child: Text('Waiting for verification emojis...')),
                ],
              )
            else if (_session.state == SasVerificationState.askSas) ...[
              const Text(
                'Confirm that these emojis match in the same order on your other device:',
                style: TextStyle(fontSize: 13),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 12,
                runSpacing: 12,
                alignment: WrapAlignment.center,
                children: _session.emojis
                    .map(
                      (item) => Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            item.emoji,
                            style: const TextStyle(fontSize: 28),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            item.name,
                            style: const TextStyle(fontSize: 11),
                          ),
                        ],
                      ),
                    )
                    .toList(),
              ),
            ] else if (_session.state == SasVerificationState.done)
              const Row(
                children: [
                  Icon(Icons.verified_user, color: Colors.green, size: 28),
                  SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Device verified successfully!',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        color: Colors.green,
                      ),
                    ),
                  ),
                ],
              )
            else if (_session.state == SasVerificationState.error)
              Text(
                _session.errorReason ?? 'Verification failed.',
                style: TextStyle(color: theme.colorScheme.error),
              )
            else
              const Text('Verification canceled.'),
          ],
        ),
      ),
      actions: [
        if (_session.state == SasVerificationState.done ||
            _session.state == SasVerificationState.error ||
            _session.state == SasVerificationState.canceled)
          ElevatedButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(
              _session.state == SasVerificationState.done ? 'Done' : 'Close',
            ),
          )
        else if (_session.state == SasVerificationState.askAccept) ...[
          TextButton(
            onPressed: _isBusy ? null : _cancel,
            child: const Text('Decline'),
          ),
          ElevatedButton(
            onPressed: _isBusy ? null : _confirm,
            child: const Text('Accept'),
          ),
        ] else if (_session.state == SasVerificationState.askSas) ...[
          TextButton(
            onPressed: _isBusy ? null : _cancel,
            child: const Text("They Don't Match"),
          ),
          ElevatedButton(
            onPressed: _isBusy ? null : _confirm,
            child: const Text('They Match'),
          ),
        ] else
          TextButton(
            onPressed: _isBusy ? null : _cancel,
            child: const Text('Cancel'),
          ),
      ],
    );
  }
}

class _RenameDeviceDialog extends StatefulWidget {
  final MatrixVerificationService verification;
  final MatrixDevice device;

  const _RenameDeviceDialog({
    required this.verification,
    required this.device,
  });

  @override
  State<_RenameDeviceDialog> createState() => _RenameDeviceDialogState();
}

class _RenameDeviceDialogState extends State<_RenameDeviceDialog> {
  late final TextEditingController _controller;
  bool _isSaving = false;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.device.displayName);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final newName = _controller.text.trim();
    if (newName.isEmpty) {
      Navigator.pop(context);
      return;
    }

    setState(() => _isSaving = true);
    try {
      await widget.verification.renameDevice(widget.device.deviceId, newName);
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) {
        setState(() => _isSaving = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to rename device: $e')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Rename Device Session'),
      content: TextField(
        controller: _controller,
        decoration: const InputDecoration(
          labelText: 'Device Display Name',
          border: OutlineInputBorder(),
        ),
        autofocus: true,
      ),
      actions: [
        TextButton(
          onPressed: _isSaving ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          onPressed: _isSaving ? null : _save,
          child: const Text('Save'),
        ),
      ],
    );
  }
}
