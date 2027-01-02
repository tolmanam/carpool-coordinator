import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/models.dart';
import '../services/carpool_matrix_service.dart';
import '../services/database_service.dart';
import '../services/pii_consent_service.dart';

/// Opens the Per-Child PII Consent management bottom sheet for a Circle.
Future<void> showPiiConsentSheet({
  required BuildContext context,
  required String familyRoomId,
  required String circleRoomId,
  String? circleName,
  String? initialDriverUserId,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => PiiConsentSheet(
      familyRoomId: familyRoomId,
      circleRoomId: circleRoomId,
      circleName: circleName,
      initialDriverUserId: initialDriverUserId,
    ),
  );
}

class PiiConsentSheet extends StatefulWidget {
  final String familyRoomId;
  final String circleRoomId;
  final String? circleName;
  final String? initialDriverUserId;

  const PiiConsentSheet({
    super.key,
    required this.familyRoomId,
    required this.circleRoomId,
    this.circleName,
    this.initialDriverUserId,
  });

  @override
  State<PiiConsentSheet> createState() => _PiiConsentSheetState();
}

class _PiiConsentSheetState extends State<PiiConsentSheet> {
  bool _isLoading = true;
  bool _isBusy = false;
  String? _errorMessage;
  List<String> _drivers = [];
  List<FamilyMember> _children = [];
  Map<String, PiiGrantStatus> _grantsByDriver = {};

  @override
  void initState() {
    super.initState();
    _loadConsentState();
  }

  Future<void> _loadConsentState() async {
    final carpool = Provider.of<CarpoolMatrixService>(context, listen: false);
    final piiConsent = Provider.of<PiiConsentService>(context, listen: false);
    final db = Provider.of<DatabaseService>(context, listen: false);

    try {
      final poolDrivers =
          await carpool.loadPotentialDriversForCircle(widget.circleRoomId);
      final members = widget.familyRoomId.isNotEmpty
          ? await db.getFamilyMembers(widget.familyRoomId)
          : <FamilyMember>[];
      final children =
          members.where((m) => m.role == 'child' || !m.isAdult).toList();

      final grants = widget.familyRoomId.isNotEmpty
          ? await piiConsent.listGrantsForCircle(
              familyRoomId: widget.familyRoomId,
              circleRoomId: widget.circleRoomId,
            )
          : <PiiGrantStatus>[];

      final grantsMap = {for (final g in grants) g.driverUserId: g};
      final allDrivers = <String>{
        ...poolDrivers,
        ...grantsMap.keys,
        if (widget.initialDriverUserId != null &&
            widget.initialDriverUserId!.trim().isNotEmpty)
          widget.initialDriverUserId!.trim(),
      }.toList()
        ..sort();

      if (!mounted) return;
      setState(() {
        _drivers = allDrivers;
        _children = children;
        _grantsByDriver = grantsMap;
        _isLoading = false;
        _errorMessage = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _errorMessage = 'Failed to load consent status: $e';
      });
    }
  }

  Future<void> _toggleField({
    required String driverUserId,
    required String memberId,
    required PiiField field,
    required bool enabled,
  }) async {
    if (widget.familyRoomId.isEmpty) {
      setState(() {
        _errorMessage =
            'Create your Family Space in Settings before sharing child consent.';
      });
      return;
    }

    final piiConsent = Provider.of<PiiConsentService>(context, listen: false);
    final existing = _grantsByDriver[driverUserId];
    final currentFields = Set<PiiField>.from(
      existing?.childrenFields[memberId] ?? const <PiiField>{},
    );
    if (enabled) {
      currentFields.add(field);
    } else {
      currentFields.remove(field);
    }

    setState(() {
      _isBusy = true;
      _errorMessage = null;
    });

    try {
      await piiConsent.grantOrUpdateChildConsent(
        familyRoomId: widget.familyRoomId,
        circleRoomId: widget.circleRoomId,
        memberId: memberId,
        driverUserId: driverUserId,
        fields: currentFields,
      );
      await _loadConsentState();
    } catch (e) {
      if (!mounted) return;
      setState(() => _errorMessage = 'Could not update consent: $e');
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Future<void> _revokeDriver(String driverUserId) async {
    if (widget.familyRoomId.isEmpty) return;
    final piiConsent = Provider.of<PiiConsentService>(context, listen: false);

    setState(() {
      _isBusy = true;
      _errorMessage = null;
    });

    try {
      await piiConsent.revokeConsent(
        familyRoomId: widget.familyRoomId,
        circleRoomId: widget.circleRoomId,
        driverUserId: driverUserId,
      );
      await _loadConsentState();
    } catch (e) {
      if (!mounted) return;
      setState(() => _errorMessage = 'Could not revoke consent: $e');
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  ({String label, Color color}) _badgeForState(GrantDeliveryState? state) {
    return switch (state) {
      GrantDeliveryState.awaitingDriverJoin => (
          label: 'awaitingDriverJoin',
          color: Colors.amber.shade800,
        ),
      GrantDeliveryState.awaitingDriverVerification => (
          label: 'awaitingDriverVerification',
          color: Colors.deepOrange,
        ),
      GrantDeliveryState.active => (
          label: 'active',
          color: Colors.green.shade700,
        ),
      GrantDeliveryState.revoked => (
          label: 'revoked',
          color: Colors.red.shade700,
        ),
      null => (
          label: 'No grant',
          color: Colors.grey.shade600,
        ),
    };
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final maxHeight = MediaQuery.of(context).size.height * 0.85;

    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.privacy_tip_outlined, color: theme.colorScheme.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    widget.circleName != null && widget.circleName!.isNotEmpty
                        ? 'Per-Child PII Consent (${widget.circleName})'
                        : 'Per-Child PII Consent',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.close),
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: theme.colorScheme.outlineVariant),
              ),
              child: const Text(
                'E2EE Disclosure: Shared details are delivered via an encrypted, verified-devices-only grant room. '
                'End-to-end encryption cannot prevent a verified recipient from saving or screenshotting received data. '
                'Revoking stops future updates, redacts server copies, and removes the driver from the grant room.',
                style: TextStyle(fontSize: 12),
              ),
            ),
            if (_errorMessage != null) ...[
              const SizedBox(height: 8),
              Text(
                _errorMessage!,
                style: TextStyle(color: theme.colorScheme.error, fontSize: 12),
              ),
            ],
            const SizedBox(height: 12),
            if (_isLoading)
              const Padding(
                padding: EdgeInsets.all(24),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (widget.familyRoomId.isEmpty)
              const Padding(
                padding: EdgeInsets.all(16),
                child: Text(
                  'Create your Family Space in Settings before sharing child consent.',
                ),
              )
            else if (_drivers.isEmpty)
              const Padding(
                padding: EdgeInsets.all(16),
                child: Text(
                  'No drivers are registered in this Circle yet.',
                ),
              )
            else if (_children.isEmpty)
              const Padding(
                padding: EdgeInsets.all(16),
                child: Text(
                  'Add child profiles in Settings to manage per-child consent.',
                ),
              )
            else
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: _drivers.length,
                  itemBuilder: (context, index) {
                    final driverId = _drivers[index];
                    final grant = _grantsByDriver[driverId];
                    final badge = _badgeForState(grant?.state);

                    return Card(
                      margin: const EdgeInsets.only(bottom: 12),
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    driverId,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 3,
                                  ),
                                  decoration: BoxDecoration(
                                    color: badge.color.withValues(alpha: 0.14),
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(color: badge.color),
                                  ),
                                  child: Text(
                                    badge.label,
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.bold,
                                      color: badge.color,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const Divider(height: 16),
                            for (final child in _children) ...[
                              Text(
                                child.name,
                                style: theme.textTheme.labelLarge,
                              ),
                              for (final field in const [
                                (
                                  field: PiiField.addressCoords,
                                  label: 'Address & Coordinates (address_coords)',
                                ),
                                (
                                  field: PiiField.medicalNotes,
                                  label: 'Medical Notes (medical_notes)',
                                ),
                                (
                                  field: PiiField.emergencyContact,
                                  label: 'Emergency Contact (emergency_contact)',
                                ),
                              ])
                                CheckboxListTile(
                                  dense: true,
                                  contentPadding: EdgeInsets.zero,
                                  title: Text(
                                    field.label,
                                    style: const TextStyle(fontSize: 13),
                                  ),
                                  value: grant?.childrenFields[child.memberId]
                                          ?.contains(field.field) ??
                                      false,
                                  onChanged: _isBusy
                                      ? null
                                      : (val) => _toggleField(
                                            driverUserId: driverId,
                                            memberId: child.memberId,
                                            field: field.field,
                                            enabled: val ?? false,
                                          ),
                                ),
                            ],
                            if (grant != null &&
                                grant.state != GrantDeliveryState.revoked)
                              Align(
                                alignment: Alignment.centerRight,
                                child: TextButton.icon(
                                  onPressed: _isBusy
                                      ? null
                                      : () => _revokeDriver(driverId),
                                  icon: const Icon(
                                    Icons.remove_circle_outline,
                                    color: Colors.red,
                                    size: 18,
                                  ),
                                  label: const Text(
                                    'Revoke All',
                                    style: TextStyle(color: Colors.red),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }
}
