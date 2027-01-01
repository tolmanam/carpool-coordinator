import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../services/matrix_service.dart';
import '../services/matrix_ssss.dart';
import '../services/database_service.dart';
import '../models/models.dart';
import '../widgets/about_app_dialog.dart';
import '../config/app_info.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final _familyNameController = TextEditingController();
  final _familyAddressController = TextEditingController();
  final Set<String> _userRoles = {'Parent', 'Driver'};
  String _notificationSound = 'Default';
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

  @override
  void initState() {
    super.initState();
    _loadSettings();
  }

  Future<void> _loadSettings() async {
    final db = Provider.of<DatabaseService>(context, listen: false);
    final matrix = Provider.of<MatrixService>(context, listen: false);

    final userMatrixId = matrix.username.startsWith('@') ? matrix.username : '@${matrix.username}:matrix.org';
    final family = await db.getFamily(userMatrixId);

    if (family != null) {
      _familyNameController.text = family.familyName;
      _familyAddressController.text = family.addressText;
    } else {
      _familyNameController.text = 'The ${matrix.username.replaceAll('@', '').split(':').first} Family';
      _familyAddressController.text = '';
    }

    final sound = await db.getSetting('notification_sound');
    if (sound != null) {
      _notificationSound = sound;
    } else if (matrix.notificationSound.isNotEmpty) {
      _notificationSound = matrix.notificationSound;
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
    final members = await db.getAllFamilyMembers();
    if (mounted) {
      setState(() {
        _familyMembers = members;
      });
    }
  }

  void _handleAddFamilyMember() async {
    final name = _memberNameController.text.trim();
    if (name.isEmpty) return;

    final db = Provider.of<DatabaseService>(context, listen: false);
    final matrix = Provider.of<MatrixService>(context, listen: false);
    final userMatrixId = matrix.username.startsWith('@') ? matrix.username : '@${matrix.username}:matrix.org';

    // Ensure parent family row exists to satisfy foreign key constraint on cached_family_members.
    var family = await db.getFamily(userMatrixId);
    family ??= Family(
      matrixId: userMatrixId,
      familyName: _familyNameController.text.trim().isNotEmpty
          ? _familyNameController.text.trim()
          : 'My Family',
      latitude: 0.0,
      longitude: 0.0,
      addressText: _familyAddressController.text.trim(),
      lastUpdated: DateTime.now().millisecondsSinceEpoch,
    );

    final member = FamilyMember(
      memberId: 'member_${DateTime.now().millisecondsSinceEpoch}',
      matrixId: userMatrixId,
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
      maxDetourMinutes: int.tryParse(_memberMaxDetourController.text.trim()) ?? 15,
      supportsBoosterSeats: _memberSupportsBooster,
    );

    final existingMembers = await db.getFamilyMembers(userMatrixId);
    await matrix.saveFamilyProfile(family, [...existingMembers, member]);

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
  }

  void _saveFamilyDetails() async {
    final db = Provider.of<DatabaseService>(context, listen: false);
    final matrix = Provider.of<MatrixService>(context, listen: false);

    final userMatrixId = matrix.username.startsWith('@') ? matrix.username : '@${matrix.username}:matrix.org';
    final name = _familyNameController.text.trim();

    if (name.isNotEmpty) {
      final existingFamily = await db.getFamily(userMatrixId);
      final updatedFamily = Family(
        matrixId: userMatrixId,
        familyName: name,
        latitude: existingFamily?.latitude ?? 0.0,
        longitude: existingFamily?.longitude ?? 0.0,
        addressText: _familyAddressController.text.trim(),
        lastUpdated: DateTime.now().millisecondsSinceEpoch,
      );
      final members = await db.getFamilyMembers(userMatrixId);
      await matrix.saveFamilyProfile(updatedFamily, members);

      await matrix.saveUserPreferences(notificationSound: _notificationSound);
      await _loadFamilyMembers();

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Family details and settings saved to database!')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final matrix = Provider.of<MatrixService>(context);

    if (_isLoading) {
      return const Center(child: CircularProgressIndicator());
    }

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
                  Text('Signed in as: ${matrix.username}', style: const TextStyle(fontWeight: FontWeight.bold)),
                  Text('Homeserver: ${matrix.homeserver}', style: TextStyle(color: theme.colorScheme.onSurfaceVariant)),
                  if (matrix.deviceId.isNotEmpty)
                    Text('Current Device ID: ${matrix.deviceId}', style: TextStyle(color: theme.colorScheme.onSurfaceVariant, fontSize: 12)),
                  const Divider(height: 24),

                  Text('Theme', style: theme.textTheme.labelLarge),
                  const SizedBox(height: 8),
                  SegmentedButton<String>(
                    segments: const [
                      ButtonSegment(value: 'light', label: Text('Light'), icon: Icon(Icons.light_mode, size: 16)),
                      ButtonSegment(value: 'dark', label: Text('Dark'), icon: Icon(Icons.dark_mode, size: 16)),
                    ],
                    selected: {matrix.themeMode == 'dark' ? 'dark' : 'light'},
                    onSelectionChanged: (val) {
                      matrix.saveUserPreferences(themeMode: val.first);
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
                      const {'Default', 'Chime', 'Mute'}.contains(matrix.notificationSound)
                          ? matrix.notificationSound
                          : _notificationSound,
                    },
                    onSelectionChanged: (val) {
                      setState(() => _notificationSound = val.first);
                      matrix.saveUserPreferences(notificationSound: val.first);
                    },
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Theme and notification sound sync via Matrix account data (org.carpool.user_settings).',
                    style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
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

          // Unverified Session Warning Banner
          if (!matrix.isCurrentDeviceVerified)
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
                      Icon(Icons.shield_outlined, color: Colors.amber.shade800, size: 22),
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
                    'Messages and location streaming may be unencrypted until this session is verified with your Matrix Security Key or Recovery Passphrase.',
                    style: TextStyle(fontSize: 13),
                  ),
                  const SizedBox(height: 10),
                  ElevatedButton.icon(
                    onPressed: () => _showSecurityKeyVerificationDialog(matrix),
                    icon: const Icon(Icons.vpn_key, size: 16),
                    label: const Text('Verify with Security Key'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.amber.shade800,
                      foregroundColor: Colors.white,
                    ),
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
                      Text('Registered Sessions (${matrix.devices.length})', style: theme.textTheme.labelLarge),
                      IconButton(
                        icon: const Icon(Icons.refresh, size: 20),
                        onPressed: () => matrix.fetchDevices(),
                        tooltip: 'Refresh Device List',
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  if (matrix.devices.isEmpty)
                    const Text('No registered devices found.')
                  else
                    ...matrix.devices.map((device) {
                      final isCurrent = device.deviceId == matrix.deviceId || device.isCurrent;
                      Color statusColor = Colors.orange;
                      if (device.verificationStatus == 'Verified') statusColor = Colors.green;
                      if (device.verificationStatus == 'Blocked') statusColor = Colors.red;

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
                                    : (device.verificationStatus == 'Blocked' ? Icons.block : Icons.gpp_maybe),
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
                                          style: const TextStyle(fontWeight: FontWeight.bold),
                                        ),
                                      ),
                                      if (isCurrent) ...[
                                        const SizedBox(width: 6),
                                        Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                          decoration: BoxDecoration(
                                            color: theme.colorScheme.primaryContainer,
                                            borderRadius: BorderRadius.circular(4),
                                          ),
                                          child: Text(
                                            'This Device',
                                            style: TextStyle(
                                              fontSize: 10,
                                              fontWeight: FontWeight.bold,
                                              color: theme.colorScheme.onPrimaryContainer,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    'ID: ${device.deviceId} • Status: ${device.verificationStatus}',
                                    style: TextStyle(fontSize: 12, color: theme.colorScheme.onSurfaceVariant),
                                  ),
                                  if (device.lastSeenIp.isNotEmpty || device.lastSeenTs > 0) ...[
                                    const SizedBox(height: 2),
                                    Text(
                                      _formatLastSeen(device),
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: theme.colorScheme.onSurfaceVariant,
                                      ),
                                    ),
                                  ],
                                  const SizedBox(height: 2),
                                  Text(
                                    'Fingerprint: ${device.fingerprint.isNotEmpty ? device.fingerprint : 'Not published'}',
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontFamily: 'monospace',
                                      color: theme.colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            PopupMenuButton<String>(
                              onSelected: (val) {
                                switch (val) {
                                  case 'verify_key':
                                    _showSecurityKeyVerificationDialog(matrix);
                                    break;
                                  case 'view_fingerprint':
                                    _showFingerprintDialog(device);
                                    break;
                                  case 'rename':
                                    _showRenameDeviceDialog(matrix, device);
                                    break;
                                  case 'block':
                                    matrix.blockDevice(device.deviceId, true);
                                    break;
                                  case 'unblock':
                                    matrix.blockDevice(device.deviceId, false);
                                    break;
                                  case 'delete':
                                    _showDeleteDeviceConfirmationDialog(matrix, device, isCurrent);
                                    break;
                                }
                              },
                              itemBuilder: (ctx) => [
                                if (isCurrent && device.verificationStatus != 'Verified')
                                  const PopupMenuItem(
                                    value: 'verify_key',
                                    child: Row(
                                      children: [
                                        Icon(Icons.vpn_key, size: 18),
                                        SizedBox(width: 8),
                                        Expanded(child: Text('Verify with Security Key')),
                                      ],
                                    ),
                                  ),
                                const PopupMenuItem(
                                  value: 'view_fingerprint',
                                  child: Row(
                                    children: [
                                      Icon(Icons.fingerprint, size: 18),
                                      SizedBox(width: 8),
                                      Expanded(child: Text('View Fingerprint')),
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
                                        Icon(Icons.check_circle_outline, size: 18, color: Colors.green),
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
                                        Icon(Icons.block, size: 18, color: Colors.red),
                                        SizedBox(width: 8),
                                        Expanded(child: Text('Block Device')),
                                      ],
                                    ),
                                  ),
                                PopupMenuItem(
                                  value: 'delete',
                                  child: Row(
                                    children: [
                                      const Icon(Icons.delete_outline, size: 18, color: Colors.red),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Text(
                                          isCurrent ? 'Sign Out This Device' : 'Log Out Device',
                                          style: const TextStyle(color: Colors.red),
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
                  Text('My Roles (Multi-Select)', style: theme.textTheme.labelLarge),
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
                    Text('Registered Family Members (${_familyMembers.length})', style: theme.textTheme.labelLarge),
                    const SizedBox(height: 8),
                    ..._familyMembers.map((m) => ListTile(
                          leading: CircleAvatar(
                            child: Text(m.name.isNotEmpty ? m.name[0].toUpperCase() : '?'),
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
                              final db = Provider.of<DatabaseService>(context, listen: false);
                              final matrix = Provider.of<MatrixService>(context, listen: false);
                              await db.deleteFamilyMember(m.memberId);
                              final fam = await db.getFamily(m.matrixId);
                              if (fam != null) {
                                final remaining = await db.getFamilyMembers(m.matrixId);
                                await matrix.saveFamilyProfile(fam, remaining);
                              }
                              await _loadFamilyMembers();
                            },
                          ),
                        )),
                    const Divider(height: 24),
                  ],

                  Text('Add Family Member Profile', style: theme.textTheme.labelLarge),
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
                          onChanged: (val) => setState(() => _memberIsAdult = val ?? true),
                        ),
                      ),
                      Expanded(
                        child: CheckboxListTile(
                          title: const Text('Can Drive'),
                          value: _memberCanDrive,
                          onChanged: (val) => setState(() => _memberCanDrive = val ?? false),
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
                    const Text('Driver Credentials & Preferences (Optional, US-210 & US-208)', style: TextStyle(fontWeight: FontWeight.bold)),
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
                      title: const Text('Active Vehicle Insurance Attestation (Optional)'),
                      value: _memberInsuranceAttestation,
                      onChanged: (val) => setState(() => _memberInsuranceAttestation = val ?? false),
                    ),
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Annual Liability Terms Confirmed (Optional)'),
                      value: _memberLiabilityConfirmed,
                      onChanged: (val) => setState(() => _memberLiabilityConfirmed = val ?? false),
                    ),
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Vehicle Supports Booster Seats (US-211)'),
                      value: _memberSupportsBooster,
                      onChanged: (val) => setState(() => _memberSupportsBooster = val ?? true),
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
              onPressed: () => _showLogoutConfirmationDialog(matrix),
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
              subtitle: const Text('Version ${AppInfo.appVersion} (${AppInfo.gitTag})'),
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

  Future<void> _showSecurityKeyVerificationDialog(MatrixService matrix) async {
    final success = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => _SecurityKeyVerificationDialog(matrix: matrix),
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
            Text('Device: ${device.displayName}', style: const TextStyle(fontWeight: FontWeight.bold)),
            Text('Device ID: ${device.deviceId}', style: const TextStyle(fontSize: 12)),
            const SizedBox(height: 12),
            const Text('Ed25519 Identity Key Fingerprint:', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
            const SizedBox(height: 6),
            Container(
              padding: const EdgeInsets.all(10),
              width: double.infinity,
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
                borderRadius: BorderRadius.circular(6),
              ),
              child: SelectableText(
                device.fingerprint.isNotEmpty ? device.fingerprint : 'Not published',
                style: const TextStyle(fontFamily: 'monospace', fontSize: 13, fontWeight: FontWeight.bold),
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

  void _showRenameDeviceDialog(MatrixService matrix, MatrixDevice device) async {
    final controller = TextEditingController(text: device.displayName);
    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Rename Device Session'),
        content: TextField(
          controller: controller,
          decoration: const InputDecoration(
            labelText: 'Device Display Name',
            border: OutlineInputBorder(),
          ),
          autofocus: true,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () async {
              final newName = controller.text.trim();
              if (newName.isNotEmpty) {
                await matrix.renameDevice(device.deviceId, newName);
              }
              if (ctx.mounted) Navigator.pop(ctx);
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
    controller.dispose();
  }

  void _showLogoutConfirmationDialog(MatrixService matrix) {
    final db = Provider.of<DatabaseService>(context, listen: false);
    showDialog(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: const Text('Logout & Clear Local Cache'),
        content: const Text(
          'Logging out will wipe all locally cached SQLite data on this device. '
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
              await db.purgeAllData();
              await matrix.logout();
            },
            child: const Text('Logout & Clear'),
          ),
        ],
      ),
    );
  }

  void _showDeleteDeviceConfirmationDialog(
      MatrixService matrix, MatrixDevice device, bool isCurrent) {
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
              await matrix.deleteDevice(device.deviceId);
            },
            child: const Text('Confirm'),
          ),
        ],
      ),
    );
  }
}

class _SecurityKeyVerificationDialog extends StatefulWidget {
  final MatrixService matrix;

  const _SecurityKeyVerificationDialog({required this.matrix});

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
      await widget.matrix.verifyCurrentDeviceWithSecurityKey(input);
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } on MatrixSsssNotConfiguredException {
      if (!mounted) return;
      setState(() {
        _isVerifying = false;
        _errorMessage =
            'No recovery key is set up for this account. Set one up in Element or Cinny first.';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isVerifying = false;
        _errorMessage = e
            .toString()
            .replaceAll('Exception: ', '')
            .replaceAll('FormatException: ', '');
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
              'Enter your Matrix Recovery Key (Base58, e.g. from Element: "Es...") or Recovery Passphrase to verify this session and establish cryptographic trust.',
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
                    'Enter your recovery key (48 characters, starts with Es) or recovery passphrase.',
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
