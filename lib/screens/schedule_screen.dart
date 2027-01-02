import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../models/models.dart';
import '../services/carpool_matrix_service.dart';
import '../services/database_service.dart';
import '../services/ical_parser_service.dart';
import '../services/matrix_session_service.dart';
import '../services/pii_consent_service.dart';
import '../services/route_optimizer_service.dart';
import '../widgets/empty_state_widget.dart';
import '../widgets/pii_consent_sheet.dart';
import 'active_route_screen.dart';
import 'onboarding_screen.dart';

class ScheduleScreen extends StatefulWidget {
  /// Optionally controls whether the filter window pane starts open.
  final bool initialShowFilters;

  const ScheduleScreen({super.key, this.initialShowFilters = false});

  @override
  State<ScheduleScreen> createState() => _ScheduleScreenState();
}

class _ScheduleScreenState extends State<ScheduleScreen> {
  bool _isLoading = true;
  late bool _showFilterPane;

  List<Schedule> _schedules = [];
  Map<String, Schedule> _scheduleById = {};
  List<CarpoolCircle> _circles = [];
  List<LocalIcalEvent> _events = [];
  List<Signup> _signups = [];
  List<FamilyMember> _members = [];
  Map<String, FamilyMember> _memberById = {};
  List<OrganizationParticipant> _orgParticipants = [];
  List<Announcement> _announcements = [];
  String? _familyRoomId;

  final Set<String> _selectedScheduleIds = {};
  final Set<String> _selectedMemberIds = {};
  final Set<String> _knownScheduleIds = {};
  final Set<String> _knownMemberIds = {};

  CarpoolMatrixService? _carpoolService;
  Timer? _carpoolRefreshDebounce;

  @override
  void initState() {
    super.initState();
    _showFilterPane = widget.initialShowFilters;
    _loadData();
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
        _loadData().catchError((Object e) {
          debugPrint('ScheduleScreen sync refresh failed: $e');
        }),
      );
    });
  }

  @override
  void dispose() {
    _carpoolRefreshDebounce?.cancel();
    _carpoolService?.removeListener(_onCarpoolChanged);
    super.dispose();
  }

  void _showErrorSnackBar(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  Future<void> _loadData() async {
    final db = Provider.of<DatabaseService>(context, listen: false);
    final carpool = Provider.of<CarpoolMatrixService>(context, listen: false);

    final schedules = await db.getSchedules();
    final circles = await db.getAllCarpoolCircles();
    final events = await db.getAllIcalEvents();
    final signups = await db.getAllSignups();
    final anns = await db.getAllAnnouncements();
    final members = await db.getAllFamilyMembers();
    final orgParticipants = await db.getAllOrgParticipants();

    var familyRoomId = carpool.activeFamilyRoomId;
    if (familyRoomId == null || familyRoomId.isEmpty) {
      final families = await db.getAllFamilies();
      if (families.isNotEmpty) {
        familyRoomId = families.first.familyRoomId;
      }
    }

    if (mounted) {
      setState(() {
        _schedules = schedules;
        _scheduleById = {for (final s in schedules) s.scheduleId: s};
        _circles = circles;
        _events = events;
        _signups = signups;
        _announcements = anns;
        _members = members;
        _memberById = {for (final m in members) m.memberId: m};
        _orgParticipants = orgParticipants;
        _familyRoomId = familyRoomId;

        // Default newly discovered schedules/participants to checked while preserving user toggles.
        final currentSchedIds = schedules.map((s) => s.scheduleId).toSet();
        for (final id in currentSchedIds) {
          if (!_knownScheduleIds.contains(id)) {
            _selectedScheduleIds.add(id);
          }
        }
        _selectedScheduleIds.removeWhere((id) => !currentSchedIds.contains(id));
        _knownScheduleIds
          ..clear()
          ..addAll(currentSchedIds);

        final currentMemberIds = members.map((m) => m.memberId).toSet();
        for (final id in currentMemberIds) {
          if (!_knownMemberIds.contains(id)) {
            _selectedMemberIds.add(id);
          }
        }
        _selectedMemberIds.removeWhere((id) => !currentMemberIds.contains(id));
        _knownMemberIds
          ..clear()
          ..addAll(currentMemberIds);

        _isLoading = false;
      });
    }
  }

  String _resolveCircleRoomId(String scheduleId, {String? fallbackCircleId}) {
    if (fallbackCircleId != null && fallbackCircleId.isNotEmpty) {
      return fallbackCircleId;
    }
    final circle = _circles.where((c) => c.orgId == scheduleId).firstOrNull;
    if (circle != null) {
      return circle.matrixRoomId.isNotEmpty
          ? circle.matrixRoomId
          : circle.circleId;
    }
    return scheduleId;
  }

  String? _resolveCircleName(String circleRoomId) {
    final circle = _circles
        .where(
          (c) =>
              c.matrixRoomId == circleRoomId || c.circleId == circleRoomId,
        )
        .firstOrNull;
    return circle?.name;
  }

  /// Returns all participant memberIds linked to [event]:
  /// org participants for its schedule, plus rider AND driver signups for this occurrence.
  Set<String> _participantsForEvent(LocalIcalEvent event) {
    final ids = <String>{};
    for (final op in _orgParticipants) {
      if (op.orgId == event.scheduleId) {
        ids.add(op.memberId);
      }
    }
    for (final s in _signups) {
      if (s.scheduleId == event.scheduleId &&
          s.eventTimestamp == event.startTime &&
          s.status != 'canceled') {
        ids.add(s.memberId);
      }
    }
    return ids;
  }

  bool get _hasActiveFilters {
    final allScheds =
        _schedules.every((s) => _selectedScheduleIds.contains(s.scheduleId));
    final allMembers =
        _members.every((m) => _selectedMemberIds.contains(m.memberId));
    return !allScheds || !allMembers;
  }

  List<LocalIcalEvent> _getVisibleEvents() {
    final allMembersSelected = _members.isEmpty ||
        _members.every((m) => _selectedMemberIds.contains(m.memberId));

    return _events.where((event) {
      if (!_selectedScheduleIds.contains(event.scheduleId)) return false;
      if (allMembersSelected) return true;
      final eventParticipants = _participantsForEvent(event);
      return eventParticipants.any(_selectedMemberIds.contains);
    }).toList();
  }

  List<Announcement> _getVisibleAnnouncements() {
    return _announcements
        .where((ann) => _selectedScheduleIds.contains(ann.scheduleId))
        .toList();
  }

  void _selectAllFilters() {
    setState(() {
      _selectedScheduleIds
        ..clear()
        ..addAll(_schedules.map((s) => s.scheduleId));
      _selectedMemberIds
        ..clear()
        ..addAll(_members.map((m) => m.memberId));
    });
  }

  Future<void> _showConsentRequiredDialog({
    required String circleRoomId,
    String? driverUserId,
  }) async {
    final openSheet = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.privacy_tip_outlined, color: Colors.orange),
            SizedBox(width: 8),
            Expanded(child: Text('Parental Consent Required')),
          ],
        ),
        content: const Text(
          "Parental consent required before joining this driver's route",
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton.icon(
            onPressed: () => Navigator.pop(ctx, true),
            icon: const Icon(Icons.privacy_tip_outlined, size: 18),
            label: const Text('Manage Consent'),
          ),
        ],
      ),
    );
    if (openSheet == true && mounted) {
      await showPiiConsentSheet(
        context: context,
        familyRoomId: _familyRoomId ?? '',
        circleRoomId: circleRoomId,
        circleName: _resolveCircleName(circleRoomId),
        initialDriverUserId: driverUserId,
      );
    }
  }

  void _handleSendAnnouncementDialog() {
    if (_schedules.isEmpty) return;
    final carpool = Provider.of<CarpoolMatrixService>(context, listen: false);

    showDialog<bool>(
      context: context,
      builder: (_) => _AnnouncementDialog(
        schedules: _schedules,
        resolveCircleRoomId: _resolveCircleRoomId,
        carpool: carpool,
      ),
    ).then((sent) {
      if (sent == true && mounted) {
        unawaited(
          _loadData().catchError((Object e) {
            _showErrorSnackBar('Failed to refresh schedule: $e');
          }),
        );
      }
    });
  }

  void _showOnboarding() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => OnboardingScreen(
          onCompleted: () => Navigator.pop(context),
        ),
      ),
    );
  }

  Future<FamilyMember?> _pickParticipant(
    String title,
    List<FamilyMember> candidates,
    Set<String> signedUpIds,
    String activeLabel,
  ) {
    return showDialog<FamilyMember>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: candidates.map((m) {
            final isSignedUp = signedUpIds.contains(m.memberId);
            return ListTile(
              leading: Icon(
                isSignedUp ? Icons.check_circle : Icons.person_outline,
                color: isSignedUp ? Colors.green : null,
              ),
              title: Text(m.name),
              subtitle: Text(isSignedUp ? activeLabel : 'Tap to sign up'),
              onTap: () => Navigator.pop(ctx, m),
            );
          }).toList(),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, null),
            child: const Text('Cancel'),
          ),
        ],
      ),
    );
  }

  List<FamilyMember> _childCandidates(MatrixSessionService session) {
    final children =
        _members.where((m) => m.role == 'child' || !m.isAdult).toList();
    if (children.isNotEmpty) return children;
    return [
      FamilyMember(
        memberId: 'child_${session.userId}',
        familyRoomId: _familyRoomId ?? '',
        name: 'Child',
        role: 'child',
        isAdult: false,
      ),
    ];
  }

  List<FamilyMember> _driverCandidates(MatrixSessionService session) {
    final drivers =
        _members.where((m) => m.role == 'parent' || m.canDrive).toList();
    if (drivers.isNotEmpty) return drivers;
    return [
      FamilyMember(
        memberId: 'parent_${session.userId}',
        familyRoomId: _familyRoomId ?? '',
        name: session.userId,
        role: 'parent',
        isAdult: true,
        canDrive: true,
      ),
    ];
  }

  Future<void> _toggleRide(LocalIcalEvent event) async {
    final db = Provider.of<DatabaseService>(context, listen: false);
    final session = Provider.of<MatrixSessionService>(context, listen: false);
    final carpool = Provider.of<CarpoolMatrixService>(context, listen: false);
    final piiConsent = Provider.of<PiiConsentService>(context, listen: false);

    final matchedSignups = _signups
        .where(
          (s) =>
              s.scheduleId == event.scheduleId &&
              s.eventTimestamp == event.startTime,
        )
        .toList();
    final children = _childCandidates(session);
    FamilyMember childMember;
    if (children.length == 1) {
      childMember = children.first;
    } else {
      final ridingIds = matchedSignups
          .where((s) => s.role == 'rider' && s.status != 'canceled')
          .map((s) => s.memberId)
          .toSet();
      final picked = await _pickParticipant(
        'Select Child for Ride',
        children,
        ridingIds,
        'Registered (tap to cancel)',
      );
      if (picked == null) return;
      childMember = picked;
    }

    final existingRiderSignup = matchedSignups.any(
      (s) =>
          s.memberId == childMember.memberId &&
          s.role == 'rider' &&
          s.status != 'canceled',
    );

    if (existingRiderSignup) {
      await db.deleteSignup(
        event.scheduleId,
        event.startTime,
        childMember.memberId,
      );
    } else {
      final driverSignup = matchedSignups
          .where((s) => s.role == 'driver' && s.status != 'canceled')
          .firstOrNull;
      final circleRoomId = _resolveCircleRoomId(
        event.scheduleId,
        fallbackCircleId: driverSignup?.circleRoomId,
      );

      // Enforce driver vehicle seat capacity (US-206) and booster seat support (US-211)
      if (driverSignup != null) {
        final existingRiderCount = matchedSignups
            .where((s) => s.role == 'rider' && s.status != 'canceled')
            .length;
        if (existingRiderCount >= driverSignup.seatCapacity) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  'Vehicle is full (${driverSignup.seatCapacity}/${driverSignup.seatCapacity} seats taken).',
                ),
                backgroundColor: Colors.redAccent,
              ),
            );
          }
          return;
        }

        if (childMember.requiresBoosterSeat) {
          final driverMember = _memberById[driverSignup.memberId] ??
              FamilyMember(
                memberId: '',
                familyRoomId: '',
                name: '',
                role: 'parent',
              );
          final usedBoosters = matchedSignups
              .where((s) => s.role == 'rider' && s.status != 'canceled')
              .fold<int>(0, (sum, s) => sum + s.boosterCount);
          if (!driverMember.supportsBoosterSeats ||
              usedBoosters + 1 > driverMember.boosterCapacity) {
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text(
                    'Vehicle does not have capacity for required booster seats.',
                  ),
                  backgroundColor: Colors.redAccent,
                ),
              );
            }
            return;
          }
        }

        // Enforce parental consent gate before confirming onto another driver's route.
        final driverMember = _memberById[driverSignup.memberId];
        final isOwnFamilyDriver =
            (driverSignup.ownerUserId.isNotEmpty &&
                driverSignup.ownerUserId == session.userId) ||
            (driverMember != null &&
                childMember.familyRoomId.isNotEmpty &&
                driverMember.familyRoomId == childMember.familyRoomId);
        if (!isOwnFamilyDriver) {
          final driverUserId = driverSignup.ownerUserId.isNotEmpty
              ? driverSignup.ownerUserId
              : (driverMember?.memberMatrixId.isNotEmpty == true
                  ? driverMember!.memberMatrixId
                  : driverSignup.memberId);
          final hasConsent = await piiConsent.hasRequiredConsent(
            circleRoomId: circleRoomId,
            memberId: childMember.memberId,
            driverUserId: driverUserId,
          );
          if (!hasConsent) {
            if (mounted) {
              await _showConsentRequiredDialog(
                circleRoomId: circleRoomId,
                driverUserId: driverUserId,
              );
            }
            return;
          }
        }
      }

      String equipmentTags = '';
      int boosterCount = childMember.requiresBoosterSeat ? 1 : 0;
      bool reqPin = false;
      String handoffPin = '';

      if (mounted) {
        final dialogRes = await showDialog<Map<String, dynamic>>(
          context: context,
          builder: (_) => _RideDetailsDialog(initialBoosterCount: boosterCount),
        );

        if (dialogRes == null) return;
        equipmentTags = dialogRes['equipment'] as String? ?? '';
        boosterCount = dialogRes['booster'] as int? ?? boosterCount;
        reqPin = dialogRes['pin_required'] as bool? ?? false;
        handoffPin = dialogRes['handoff_pin'] as String? ?? '';
      }

      final status = driverSignup != null ? 'claimed' : 'requested';
      try {
        await carpool.sendSignup(
          circleRoomId: circleRoomId,
          scheduleId: event.scheduleId,
          memberId: childMember.memberId,
          role: 'rider',
          status: status,
          eventTimestamp: event.startTime,
          equipmentTags: equipmentTags,
          boosterCount: boosterCount,
          claimedByDriverId: driverSignup?.memberId ?? '',
          handoffPinRequired: reqPin,
          handoffPin: handoffPin,
        );
      } catch (e) {
        _showErrorSnackBar('Failed to update ride signup: $e');
        return;
      }
    }

    try {
      await _loadData();
    } catch (e) {
      _showErrorSnackBar('Failed to refresh schedule: $e');
    }
  }

  Future<void> _claimRideForPassenger(
    LocalIcalEvent event,
    Signup passengerSignup,
  ) async {
    final session = Provider.of<MatrixSessionService>(context, listen: false);
    final carpool = Provider.of<CarpoolMatrixService>(context, listen: false);
    final piiConsent = Provider.of<PiiConsentService>(context, listen: false);
    final db = Provider.of<DatabaseService>(context, listen: false);

    final schedule = _scheduleById[event.scheduleId];
    final parentMember = _driverCandidates(session).first;
    final circleRoomId = _resolveCircleRoomId(
      event.scheduleId,
      fallbackCircleId: passengerSignup.circleRoomId,
    );

    final passengerMember = _memberById[passengerSignup.memberId];
    final isOwnFamilyPassenger =
        (passengerSignup.ownerUserId.isNotEmpty &&
            passengerSignup.ownerUserId == session.userId) ||
        (passengerMember != null &&
            parentMember.familyRoomId.isNotEmpty &&
            passengerMember.familyRoomId == parentMember.familyRoomId);

    // Enforce parental consent gate before allowing a driver to claim another family's rider.
    if (!isOwnFamilyPassenger) {
      final hasConsent = await piiConsent.hasRequiredConsent(
        circleRoomId: circleRoomId,
        memberId: passengerSignup.memberId,
        driverUserId: session.userId,
      );
      if (!hasConsent) {
        if (mounted) {
          await _showConsentRequiredDialog(
            circleRoomId: circleRoomId,
            driverUserId: session.userId,
          );
        }
        return;
      }
    }

    // US-208 Detour Threshold Preview Check using own family or consented_pii_cache
    final driverFamily = parentMember.familyRoomId.isNotEmpty
        ? await db.getFamily(parentMember.familyRoomId)
        : null;

    LocationCoord? candidate;
    if (isOwnFamilyPassenger &&
        passengerMember != null &&
        passengerMember.familyRoomId.isNotEmpty) {
      final passengerFamily = await db.getFamily(passengerMember.familyRoomId);
      if (passengerFamily != null &&
          !(passengerFamily.latitude == 0.0 &&
              passengerFamily.longitude == 0.0)) {
        candidate = RouteOptimizerService.resolveRiderLocation(
          member: passengerMember,
          family: passengerFamily,
          eventTimestamp: event.startTime,
        );
      }
    } else {
      final consented = await db.getConsentedPii(
        circleRoomId: circleRoomId,
        memberId: passengerSignup.memberId,
        driverUserId: session.userId,
      );
      if (consented != null &&
          consented.grantedFields.contains(PiiField.addressCoords) &&
          consented.latitude != null &&
          consented.longitude != null &&
          !(consented.latitude == 0.0 && consented.longitude == 0.0)) {
        candidate = RouteOptimizerService.resolveRiderLocation(
          member: FamilyMember(
            memberId: passengerSignup.memberId,
            familyRoomId: consented.familyRoomId,
            name: passengerMember?.name ?? passengerSignup.memberId,
            role: 'child',
            custodyScheduleJson: consented.custodyScheduleJson,
          ),
          family: Family(
            familyRoomId: consented.familyRoomId,
            familyName: '',
            latitude: consented.latitude!,
            longitude: consented.longitude!,
            addressText: consented.addressText,
            lastUpdated: consented.updatedAt,
          ),
          eventTimestamp: event.startTime,
        );
      }
    }

    int? timeDelta;
    final maxDetour = parentMember.maxDetourMinutes;
    if (driverFamily != null &&
        candidate != null &&
        schedule != null &&
        !(driverFamily.latitude == 0.0 && driverFamily.longitude == 0.0)) {
      final driverHome = LocationCoord(
        latitude: driverFamily.latitude,
        longitude: driverFamily.longitude,
        memberId: parentMember.memberId,
      );
      final dest = LocationCoord(
        latitude: schedule.latitude,
        longitude: schedule.longitude,
        memberId: 'dest',
      );
      final impact = RouteOptimizerService.calculateDetourImpact(
        driverHome: driverHome,
        destination: dest,
        existingRiders: [],
        candidateRider: candidate,
      );
      timeDelta = impact['time_delta_minutes'] as int;
    }

    if (mounted) {
      final confirm = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Route Impact Preview (US-208)'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (timeDelta != null) ...[
                Text('Estimated Detour Time: +$timeDelta mins'),
                Text('Driver Max Detour Limit: $maxDetour mins'),
                if (timeDelta > maxDetour) ...[
                  const SizedBox(height: 8),
                  const Text(
                    'Warning: This pickup exceeds your set detour threshold!',
                    style: TextStyle(
                      color: Colors.red,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ] else ...[
                const Text(
                  'Pickup or driver coordinates are unavailable; detour estimate skipped.',
                ),
                Text('Driver Max Detour Limit: $maxDetour mins'),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Claim Ride'),
            ),
          ],
        ),
      );

      if (confirm != true) return;
    }

    try {
      await carpool.claimPassengerRide(
        circleRoomId: circleRoomId,
        scheduleId: event.scheduleId,
        eventTimestamp: event.startTime,
        passengerMemberId: passengerSignup.memberId,
        driverMemberId: parentMember.memberId,
      );
      await _loadData();
    } catch (e) {
      _showErrorSnackBar('Failed to claim ride: $e');
    }
  }

  Future<void> _toggleDrive(LocalIcalEvent event) async {
    final db = Provider.of<DatabaseService>(context, listen: false);
    final session = Provider.of<MatrixSessionService>(context, listen: false);
    final carpool = Provider.of<CarpoolMatrixService>(context, listen: false);

    final matchedSignups = _signups
        .where(
          (s) =>
              s.scheduleId == event.scheduleId &&
              s.eventTimestamp == event.startTime,
        )
        .toList();
    final drivers = _driverCandidates(session);
    FamilyMember parentMember;
    if (drivers.length == 1) {
      parentMember = drivers.first;
    } else {
      final drivingIds = matchedSignups
          .where((s) => s.role == 'driver' && s.status != 'canceled')
          .map((s) => s.memberId)
          .toSet();
      final picked = await _pickParticipant(
        'Select Driver',
        drivers,
        drivingIds,
        'Committed to drive (tap to cancel)',
      );
      if (picked == null) return;
      parentMember = picked;
    }

    final existingDriverSignup = matchedSignups.any(
      (s) =>
          s.memberId == parentMember.memberId &&
          s.role == 'driver' &&
          s.status != 'canceled',
    );

    if (existingDriverSignup) {
      await db.deleteSignup(
        event.scheduleId,
        event.startTime,
        parentMember.memberId,
      );
    } else {
      int selectedCapacity = 4;
      if (mounted) {
        final capacityResult = await showDialog<int>(
          context: context,
          builder: (ctx) {
            int capacity = 4;
            return StatefulBuilder(
              builder: (context, setDialogState) {
                return AlertDialog(
                  title: Text('Volunteer as Driver (${parentMember.name})'),
                  content: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Specify vehicle seat capacity (excluding driver):',
                      ),
                      const SizedBox(height: 12),
                      DropdownButton<int>(
                        value: capacity,
                        isExpanded: true,
                        items: List.generate(8, (index) => index + 1)
                            .map(
                              (c) => DropdownMenuItem(
                                value: c,
                                child: Text('$c passenger seats'),
                              ),
                            )
                            .toList(),
                        onChanged: (val) {
                          if (val != null) {
                            setDialogState(() => capacity = val);
                          }
                        },
                      ),
                    ],
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx, null),
                      child: const Text('Cancel'),
                    ),
                    ElevatedButton(
                      onPressed: () => Navigator.pop(ctx, capacity),
                      child: const Text('Confirm'),
                    ),
                  ],
                );
              },
            );
          },
        );

        if (capacityResult == null) return;
        selectedCapacity = capacityResult;
      }

      final circleRoomId = _resolveCircleRoomId(event.scheduleId);
      try {
        await carpool.sendSignup(
          circleRoomId: circleRoomId,
          scheduleId: event.scheduleId,
          memberId: parentMember.memberId,
          role: 'driver',
          status: 'scheduled',
          eventTimestamp: event.startTime,
          seatCapacity: selectedCapacity,
        );
      } catch (e) {
        _showErrorSnackBar('Failed to update driver signup: $e');
        return;
      }
    }

    try {
      await _loadData();
    } catch (e) {
      _showErrorSnackBar('Failed to refresh schedule: $e');
    }
  }

  Widget _buildFilterPane(ThemeData theme) {
    return Material(
      color: theme.colorScheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        side: BorderSide(color: theme.colorScheme.outlineVariant),
        borderRadius: BorderRadius.circular(12),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 4,
              children: [
                Text(
                  'Filters',
                  style: theme.textTheme.titleSmall
                      ?.copyWith(fontWeight: FontWeight.bold),
                ),
                if (_hasActiveFilters)
                  TextButton(
                    onPressed: _selectAllFilters,
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                    ),
                    child: const Text('Select All'),
                  ),
              ],
            ),
            const Divider(height: 12),
            Text(
              'Activities',
              style: theme.textTheme.labelMedium
                  ?.copyWith(fontWeight: FontWeight.bold),
            ),
            if (_schedules.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 4),
                child: Text('No activities', style: TextStyle(fontSize: 12)),
              )
            else
              ..._schedules.map((sched) {
                return CheckboxListTile(
                  key: ValueKey('filter_schedule_${sched.scheduleId}'),
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  title:
                      Text(sched.title, style: const TextStyle(fontSize: 13)),
                  value: _selectedScheduleIds.contains(sched.scheduleId),
                  onChanged: (checked) {
                    setState(() {
                      if (checked == true) {
                        _selectedScheduleIds.add(sched.scheduleId);
                      } else {
                        _selectedScheduleIds.remove(sched.scheduleId);
                      }
                    });
                  },
                );
              }),
            const SizedBox(height: 8),
            Text(
              'Participants & Drivers',
              style: theme.textTheme.labelMedium
                  ?.copyWith(fontWeight: FontWeight.bold),
            ),
            if (_members.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 4),
                child: Text(
                  'No family members added',
                  style: TextStyle(fontSize: 12),
                ),
              )
            else
              ..._members.map((member) {
                final roleLabel = member.canDrive
                    ? 'Driver'
                    : (member.isAdult ? 'Adult' : 'Child');
                return CheckboxListTile(
                  key: ValueKey('filter_member_${member.memberId}'),
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  title:
                      Text(member.name, style: const TextStyle(fontSize: 13)),
                  subtitle:
                      Text(roleLabel, style: const TextStyle(fontSize: 11)),
                  value: _selectedMemberIds.contains(member.memberId),
                  onChanged: (checked) {
                    setState(() {
                      if (checked == true) {
                        _selectedMemberIds.add(member.memberId);
                      } else {
                        _selectedMemberIds.remove(member.memberId);
                      }
                    });
                  },
                );
              }),
          ],
        ),
      ),
    );
  }

  Widget _buildTimelineContent(
    ThemeData theme,
    MatrixSessionService session,
    List<LocalIcalEvent> visibleEvents,
    List<Announcement> visibleAnnouncements,
  ) {
    final conflicts = IcalParserService.detectScheduleConflicts(visibleEvents);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          decoration: BoxDecoration(
            color: theme.colorScheme.primaryContainer.withValues(alpha: 0.5),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            children: [
              const Icon(
                Icons.verified_user_outlined,
                color: Colors.green,
                size: 20,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  'Matrix E2EE Sync Active',
                  style: theme.textTheme.labelMedium
                      ?.copyWith(fontWeight: FontWeight.bold),
                ),
              ),
              IconButton(
                icon: const Icon(Icons.help_outline, size: 20),
                onPressed: _showOnboarding,
                tooltip: 'App Guide',
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),

        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 8,
          children: [
            Text(
              'Upcoming Commutes',
              style: theme.textTheme.titleLarge
                  ?.copyWith(fontWeight: FontWeight.bold),
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                OutlinedButton.icon(
                  onPressed: () =>
                      setState(() => _showFilterPane = !_showFilterPane),
                  icon: Icon(
                    _showFilterPane
                        ? Icons.filter_list_off
                        : Icons.filter_list,
                    size: 18,
                  ),
                  label: Text(_hasActiveFilters ? 'Filters •' : 'Filters'),
                ),
                const SizedBox(width: 8),
                OutlinedButton.icon(
                  onPressed: _handleSendAnnouncementDialog,
                  icon: const Icon(Icons.campaign, size: 18),
                  label: const Text('Announce'),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 12),

        ...visibleAnnouncements.map((ann) {
          final isUrgent = ann.isUrgent;
          return Container(
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: isUrgent ? Colors.red.shade100 : Colors.blue.shade100,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: isUrgent ? Colors.red.shade700 : Colors.blue.shade700,
              ),
            ),
            child: Row(
              children: [
                Icon(
                  isUrgent ? Icons.warning_amber : Icons.campaign,
                  color: isUrgent ? Colors.red : Colors.blue,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        ann.title,
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          color: isUrgent
                              ? Colors.red.shade900
                              : Colors.blue.shade900,
                        ),
                      ),
                      Text(
                        ann.message,
                        style: TextStyle(
                          fontSize: 12,
                          color: isUrgent
                              ? Colors.red.shade900
                              : Colors.blue.shade900,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          );
        }),

        if (conflicts.isNotEmpty)
          Container(
            margin: const EdgeInsets.only(bottom: 16),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.amber.shade100,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Colors.amber.shade700),
            ),
            child: Row(
              children: [
                const Icon(Icons.warning, color: Colors.amber, size: 24),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Schedule Conflict Detected!',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          color: Colors.black87,
                        ),
                      ),
                      Text(
                        '${conflicts.length} overlapping commute event(s) found across selected activities.',
                        style: const TextStyle(
                          fontSize: 12,
                          color: Colors.black87,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),

        if (visibleEvents.isEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Center(
                child: Column(
                  children: [
                    const Text('No events match the selected filters.'),
                    if (_hasActiveFilters) ...[
                      const SizedBox(height: 8),
                      TextButton(
                        onPressed: _selectAllFilters,
                        child: const Text('Show All Activities & Participants'),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          )
        else
          ...visibleEvents
              .map((event) => _buildEventCard(theme, session, event)),
      ],
    );
  }

  Widget _buildEventCard(
    ThemeData theme,
    MatrixSessionService session,
    LocalIcalEvent event,
  ) {
    final startDt = DateTime.fromMillisecondsSinceEpoch(event.startTime);
    final endDt = DateTime.fromMillisecondsSinceEpoch(event.endTime);
    final timeStr =
        '${DateFormat('EEE, MMM d').format(startDt)}, ${DateFormat('jm').format(startDt)} - ${DateFormat('jm').format(endDt)}';

    final schedule = _scheduleById[event.scheduleId];
    final matchedSignups = _signups
        .where(
          (s) =>
              s.scheduleId == event.scheduleId &&
              s.eventTimestamp == event.startTime &&
              s.status != 'canceled',
        )
        .toList();

    final driverSignups =
        matchedSignups.where((s) => s.role == 'driver').toList();
    final driverSignup = driverSignups.firstOrNull;
    final riderSignups =
        matchedSignups.where((s) => s.role == 'rider').toList();

    final familyChildIds =
        _childCandidates(session).map((m) => m.memberId).toSet();
    final familyDriverIds =
        _driverCandidates(session).map((m) => m.memberId).toSet();

    final isRiding =
        riderSignups.any((r) => familyChildIds.contains(r.memberId));
    final isDriving =
        driverSignups.any((d) => familyDriverIds.contains(d.memberId));

    final driverName = driverSignup != null
        ? (_memberById[driverSignup.memberId]?.name ??
            (familyDriverIds.contains(driverSignup.memberId)
                ? 'You'
                : 'Assigned Driver'))
        : 'No driver assigned yet';

    final riderNames = riderSignups
        .map((r) => _memberById[r.memberId]?.name ?? r.memberId)
        .join(', ');

    final claimedCount = riderSignups
        .where((r) => r.status == 'claimed' || r.claimedByDriverId.isNotEmpty)
        .length;

    return Card(
      margin: const EdgeInsets.only(bottom: 16),
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Text(
                    event.title,
                    style: theme.textTheme.titleMedium
                        ?.copyWith(fontWeight: FontWeight.bold),
                  ),
                ),
                if (schedule != null) ...[
                  const SizedBox(width: 8),
                  Chip(
                    visualDensity: VisualDensity.compact,
                    label: Text(
                      schedule.title,
                      style: const TextStyle(fontSize: 11),
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 4),
            Text(
              timeStr,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const Divider(height: 24),

            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest
                    .withValues(alpha: 0.5),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Column(
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.directions_car,
                        size: 18,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(width: 8),
                      const Text(
                        'Driver: ',
                        style: TextStyle(fontWeight: FontWeight.bold),
                      ),
                      Expanded(child: Text(driverName)),
                      if (driverSignup != null)
                        Chip(
                          visualDensity: VisualDensity.compact,
                          label: Text(
                            '$claimedCount/${driverSignup.seatCapacity} Seats Claimed',
                            style: const TextStyle(fontSize: 11),
                          ),
                          backgroundColor:
                              claimedCount >= driverSignup.seatCapacity
                                  ? Colors.orange.shade100
                                  : Colors.green.shade100,
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Icon(
                        Icons.group,
                        size: 18,
                        color: theme.colorScheme.secondary,
                      ),
                      const SizedBox(width: 8),
                      const Text(
                        'Riders: ',
                        style: TextStyle(fontWeight: FontWeight.bold),
                      ),
                      Expanded(
                        child: Text(
                          riderNames.isNotEmpty
                              ? riderNames
                              : 'No riders registered',
                        ),
                      ),
                    ],
                  ),
                  if (driverSignup != null && isDriving)
                    ...riderSignups
                        .where(
                          (r) =>
                              r.status == 'requested' ||
                              r.claimedByDriverId.isEmpty,
                        )
                        .map((unclaimedRider) {
                      final riderLabel = _memberById[unclaimedRider.memberId]
                              ?.name ??
                          unclaimedRider.memberId;
                      return Container(
                        margin: const EdgeInsets.only(top: 8),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.amber.shade50,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: Colors.amber.shade300),
                        ),
                        child: Row(
                          children: [
                            const Icon(
                              Icons.person_add_alt_1,
                              size: 16,
                              color: Colors.amber,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Requested Ride ($riderLabel)',
                                style: const TextStyle(fontSize: 12),
                              ),
                            ),
                            ElevatedButton(
                              style: ElevatedButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                              ),
                              onPressed: () =>
                                  _claimRideForPassenger(event, unclaimedRider),
                              child: const Text(
                                'Claim Ride',
                                style: TextStyle(fontSize: 11),
                              ),
                            ),
                          ],
                        ),
                      );
                    }),
                  if (riderSignups.any(
                    (r) => r.equipmentTags.isNotEmpty || r.boosterCount > 0,
                  )) ...[
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        const Icon(
                          Icons.work_outline,
                          size: 16,
                          color: Colors.deepOrange,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            riderSignups
                                .where(
                                  (r) =>
                                      r.equipmentTags.isNotEmpty ||
                                      r.boosterCount > 0,
                                )
                                .map(
                                  (r) =>
                                      '${r.equipmentTags.isNotEmpty ? "Gear: ${r.equipmentTags}" : ""}${r.boosterCount > 0 ? " [Booster: ${r.boosterCount}]" : ""}',
                                )
                                .join('; '),
                            style: const TextStyle(
                              fontSize: 12,
                              color: Colors.deepOrange,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 16),

            Row(
              children: [
                Expanded(
                  child: FilterChip(
                    selected: isRiding,
                    label: Text(isRiding ? 'Registered Ride' : 'Ride'),
                    avatar: Icon(
                      isRiding ? Icons.check : Icons.child_care,
                      size: 18,
                    ),
                    onSelected: (_) => _toggleRide(event),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilterChip(
                    selected: isDriving,
                    label: Text(isDriving ? 'Driving Route' : 'Drive'),
                    avatar: Icon(
                      isDriving ? Icons.check : Icons.time_to_leave,
                      size: 18,
                    ),
                    onSelected: (_) => _toggleDrive(event),
                  ),
                ),
              ],
            ),

            if (isDriving) ...[
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton.icon(
                  onPressed: () {
                    final circleRoomId = _resolveCircleRoomId(
                      event.scheduleId,
                      fallbackCircleId: driverSignup?.circleRoomId,
                    );
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => ActiveRouteScreen(
                          scheduleId: event.scheduleId,
                          circleRoomId: circleRoomId,
                          eventTimestamp: event.startTime,
                        ),
                      ),
                    );
                  },
                  icon: const Icon(Icons.navigation),
                  label: const Text('Start Driving Route'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.green,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final session = Provider.of<MatrixSessionService>(context);

    if (_isLoading) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_events.isEmpty) {
      return EmptyStateWidget(
        icon: Icons.calendar_month,
        title: 'No Commutes Scheduled',
        description:
            'Sync an iCal feed from your school or club to start coordinating rides.',
        buttonText: 'Sync iCal Feed',
        onButtonPressed: _loadData,
      );
    }

    final visibleEvents = _getVisibleEvents();
    final visibleAnnouncements = _getVisibleAnnouncements();

    return Scaffold(
      body: LayoutBuilder(
        builder: (context, constraints) {
          final isWide = constraints.maxWidth >= 720;

          if (isWide && _showFilterPane) {
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 240,
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(16, 16, 0, 16),
                    child: _buildFilterPane(theme),
                  ),
                ),
                Expanded(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(16.0),
                    child: _buildTimelineContent(
                      theme,
                      session,
                      visibleEvents,
                      visibleAnnouncements,
                    ),
                  ),
                ),
              ],
            );
          }

          return SingleChildScrollView(
            padding: const EdgeInsets.all(16.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (_showFilterPane) ...[
                  _buildFilterPane(theme),
                  const SizedBox(height: 16),
                ],
                _buildTimelineContent(
                  theme,
                  session,
                  visibleEvents,
                  visibleAnnouncements,
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _RideDetailsDialog extends StatefulWidget {
  final int initialBoosterCount;

  const _RideDetailsDialog({required this.initialBoosterCount});

  @override
  State<_RideDetailsDialog> createState() => _RideDetailsDialogState();
}

class _RideDetailsDialogState extends State<_RideDetailsDialog> {
  final _equipController = TextEditingController();
  final _pinController = TextEditingController();
  late int _boosterVal;
  bool _pinReq = false;
  String? _pinError;

  @override
  void initState() {
    super.initState();
    _boosterVal = widget.initialBoosterCount;
  }

  @override
  void dispose() {
    _equipController.dispose();
    _pinController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Ride Details & Logistics'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _equipController,
            decoration: const InputDecoration(
              labelText: 'Equipment / Cargo Tags (e.g. gear bag, cello)',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              const Text('Booster Seats Required: '),
              DropdownButton<int>(
                value: _boosterVal,
                items: [0, 1, 2, 3]
                    .map((b) => DropdownMenuItem(value: b, child: Text('$b')))
                    .toList(),
                onChanged: (v) {
                  if (v != null) setState(() => _boosterVal = v);
                },
              ),
            ],
          ),
          const SizedBox(height: 12),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Request PIN Verification for Handoff'),
            subtitle:
                const Text('Requires driver to verify PIN at pickup/dropoff'),
            value: _pinReq,
            onChanged: (v) {
              if (v != null) {
                setState(() {
                  _pinReq = v;
                  if (!_pinReq) _pinError = null;
                });
              }
            },
          ),
          if (_pinReq) ...[
            const SizedBox(height: 8),
            TextField(
              controller: _pinController,
              keyboardType: TextInputType.number,
              maxLength: 6,
              decoration: InputDecoration(
                labelText: 'Handoff PIN (4–6 digits)',
                border: const OutlineInputBorder(),
                errorText: _pinError,
              ),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, null),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          onPressed: () {
            final enteredPin = _pinController.text.trim();
            if (_pinReq &&
                (enteredPin.length < 4 ||
                    !RegExp(r'^\d+$').hasMatch(enteredPin))) {
              setState(() => _pinError = 'Enter a 4–6 digit numeric PIN');
              return;
            }
            Navigator.pop(context, {
              'equipment': _equipController.text.trim(),
              'booster': _boosterVal,
              'pin_required': _pinReq,
              'handoff_pin': _pinReq ? enteredPin : '',
            });
          },
          child: const Text('Confirm Ride Request'),
        ),
      ],
    );
  }
}

class _AnnouncementDialog extends StatefulWidget {
  final List<Schedule> schedules;
  final String Function(String scheduleId) resolveCircleRoomId;
  final CarpoolMatrixService carpool;

  const _AnnouncementDialog({
    required this.schedules,
    required this.resolveCircleRoomId,
    required this.carpool,
  });

  @override
  State<_AnnouncementDialog> createState() => _AnnouncementDialogState();
}

class _AnnouncementDialogState extends State<_AnnouncementDialog> {
  final _titleController = TextEditingController();
  final _messageController = TextEditingController();
  late String _targetScheduleId;
  bool _isUrgent = false;
  bool _isSending = false;

  @override
  void initState() {
    super.initState();
    _targetScheduleId = widget.schedules.first.scheduleId;
  }

  @override
  void dispose() {
    _titleController.dispose();
    _messageController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final title = _titleController.text.trim();
    final msg = _messageController.text.trim();
    if (title.isEmpty || msg.isEmpty) return;

    setState(() => _isSending = true);
    try {
      final circleRoomId = widget.resolveCircleRoomId(_targetScheduleId);
      await widget.carpool.sendScheduleAnnouncement(
        circleRoomId: circleRoomId,
        scheduleId: _targetScheduleId,
        title: title,
        message: msg,
        isUrgent: _isUrgent,
      );
      if (mounted) {
        Navigator.pop(context, true);
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isSending = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to broadcast announcement: $e')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Broadcast Schedule Announcement'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (widget.schedules.length > 1) ...[
            DropdownButtonFormField<String>(
              initialValue: _targetScheduleId,
              decoration: const InputDecoration(
                labelText: 'Activity / Schedule',
                border: OutlineInputBorder(),
              ),
              items: widget.schedules
                  .map(
                    (s) => DropdownMenuItem(
                      value: s.scheduleId,
                      child: Text(s.title),
                    ),
                  )
                  .toList(),
              onChanged: (v) {
                if (v != null) {
                  setState(() => _targetScheduleId = v);
                }
              },
            ),
            const SizedBox(height: 12),
          ],
          TextField(
            controller: _titleController,
            decoration: const InputDecoration(
              labelText: 'Announcement Title',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _messageController,
            maxLines: 3,
            decoration: const InputDecoration(
              labelText: 'Message Body',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          CheckboxListTile(
            title: const Text('Urgent Alert / Cancellation'),
            subtitle: const Text(
              'Dispatches high-priority org.carpool.urgent_alert event',
            ),
            value: _isUrgent,
            onChanged: (v) {
              if (v != null) setState(() => _isUrgent = v);
            },
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: _isSending ? null : () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          onPressed: _isSending ? null : _submit,
          child: const Text('Broadcast Announcement'),
        ),
      ],
    );
  }
}
