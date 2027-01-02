import 'dart:async';
import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/models.dart';
import '../services/carpool_matrix_service.dart';
import '../services/database_service.dart';
import '../services/matrix_gateway.dart';
import '../services/matrix_session_service.dart';
import '../widgets/empty_state_widget.dart';
import '../widgets/pii_consent_sheet.dart';

class CirclesScreen extends StatefulWidget {
  const CirclesScreen({super.key});

  @override
  State<CirclesScreen> createState() => _CirclesScreenState();
}

class _CirclesScreenState extends State<CirclesScreen> {
  final _orgNameController = TextEditingController();
  final _orgIcalController = TextEditingController();

  final _circleNameController = TextEditingController();
  final _circleAddressController = TextEditingController();

  final _inviteController = TextEditingController();
  final _chatMessageController = TextEditingController();

  List<Organization> _organizations = [];
  Organization? _selectedOrg;

  List<CarpoolCircle> _carpoolCircles = [];
  CarpoolCircle? _selectedCircle;

  List<FamilyMember> _allFamilyMembers = [];
  List<OrganizationParticipant> _orgParticipants = [];
  List<ChatMessage> _chatMessages = [];
  List<KnockRequest> _pendingKnocks = [];
  String? _familyRoomId;

  bool _isLoading = true;
  bool _isSyncingIcal = false;

  CarpoolMatrixService? _carpoolService;
  Timer? _carpoolRefreshDebounce;
  String? _loadedOrgId;

  @override
  void initState() {
    super.initState();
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
        _loadData(fromSync: true).catchError((Object e) {
          debugPrint('CirclesScreen sync refresh failed: $e');
        }),
      );
    });
  }

  @override
  void dispose() {
    _carpoolRefreshDebounce?.cancel();
    _carpoolService?.removeListener(_onCarpoolChanged);
    _orgNameController.dispose();
    _orgIcalController.dispose();
    _circleNameController.dispose();
    _circleAddressController.dispose();
    _inviteController.dispose();
    _chatMessageController.dispose();
    super.dispose();
  }

  void _showErrorSnackBar(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  String _orgSpaceId(Organization org) =>
      org.matrixSpaceId.isNotEmpty ? org.matrixSpaceId : org.orgId;

  String _circleRoomId(CarpoolCircle circle) =>
      circle.matrixRoomId.isNotEmpty ? circle.matrixRoomId : circle.circleId;

  Future<void> _loadData({bool fromSync = false}) async {
    final db = Provider.of<DatabaseService>(context, listen: false);
    final carpool = Provider.of<CarpoolMatrixService>(context, listen: false);

    final orgs = await db.getOrganizations();
    final familyMembers = await db.getAllFamilyMembers();
    var familyRoomId = carpool.activeFamilyRoomId;
    if (familyRoomId == null || familyRoomId.isEmpty) {
      final families = await db.getAllFamilies();
      if (families.isNotEmpty) {
        familyRoomId = families.first.familyRoomId;
      }
    }

    if (mounted) {
      setState(() {
        _organizations = orgs;
        _allFamilyMembers = familyMembers;
        _familyRoomId = familyRoomId;

        if (_organizations.isNotEmpty) {
          _selectedOrg = _selectedOrg != null &&
                  _organizations.any((o) => o.orgId == _selectedOrg!.orgId)
              ? _organizations.firstWhere((o) => o.orgId == _selectedOrg!.orgId)
              : _organizations.first;
          if (!fromSync || _selectedOrg!.orgId != _loadedOrgId) {
            _orgIcalController.text = _selectedOrg!.icalFeedUrl;
          }
          _loadedOrgId = _selectedOrg!.orgId;
        } else {
          _selectedOrg = null;
          _loadedOrgId = null;
          if (!fromSync) {
            _orgIcalController.clear();
          }
          _carpoolCircles = [];
          _selectedCircle = null;
          _pendingKnocks = [];
          _chatMessages = [];
        }
        _isLoading = false;
      });

      if (_selectedOrg != null) {
        await _loadOrgDetails(_selectedOrg!.orgId);
      }
    }
  }

  Future<void> _loadOrgDetails(String orgId) async {
    final db = Provider.of<DatabaseService>(context, listen: false);
    final carpool = Provider.of<CarpoolMatrixService>(context, listen: false);

    final rawCircles = await db.getCarpoolCircles(orgId);
    final visibleCircles = <CarpoolCircle>[];
    for (final circle in rawCircles) {
      final hidden = await carpool.isSensitiveHiddenRoom(_circleRoomId(circle));
      if (!hidden) {
        visibleCircles.add(circle);
      }
    }

    final participants = await db.getOrgParticipants(orgId);

    final org = _organizations.where((o) => o.orgId == orgId).firstOrNull;
    List<KnockRequest> knocks = [];
    if (org != null) {
      try {
        knocks = await carpool.listPendingKnocks(_orgSpaceId(org));
      } catch (e) {
        debugPrint('Error loading pending knocks for $orgId: $e');
      }
    }

    if (mounted) {
      setState(() {
        _carpoolCircles = visibleCircles;
        _orgParticipants = participants;
        _pendingKnocks = knocks;

        if (_carpoolCircles.isNotEmpty) {
          _selectedCircle = _selectedCircle != null &&
                  _carpoolCircles
                      .any((c) => c.circleId == _selectedCircle!.circleId)
              ? _carpoolCircles
                  .firstWhere((c) => c.circleId == _selectedCircle!.circleId)
              : _carpoolCircles.first;
        } else {
          _selectedCircle = null;
        }
      });

      final activeRoomId = _selectedCircle != null
          ? _circleRoomId(_selectedCircle!)
          : (org != null ? _orgSpaceId(org) : '');
      if (activeRoomId.isNotEmpty) {
        await _loadChatMessages(activeRoomId);
      } else {
        setState(() => _chatMessages = []);
      }
    }
  }

  Future<void> _loadChatMessages(String roomId) async {
    final db = Provider.of<DatabaseService>(context, listen: false);
    final carpool = Provider.of<CarpoolMatrixService>(context, listen: false);
    if (await carpool.isSensitiveHiddenRoom(roomId)) {
      if (mounted) {
        setState(() => _chatMessages = []);
      }
      return;
    }
    final msgs = await db.getChatMessages(roomId);
    if (mounted) {
      setState(() {
        _chatMessages = msgs;
      });
    }
  }

  Future<void> _handleCreateOrg() async {
    final name = _orgNameController.text.trim();
    if (name.isEmpty) return;

    final carpool = Provider.of<CarpoolMatrixService>(context, listen: false);
    try {
      final org = await carpool.createOrganization(
        name,
        _orgIcalController.text.trim(),
      );
      _orgNameController.clear();
      _orgIcalController.clear();
      await _loadData();

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Created Organization "${org.name}"')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error creating organization: $e')),
        );
      }
    }
  }

  Future<void> _handleCreateCircle() async {
    if (_selectedOrg == null) return;
    final name = _circleNameController.text.trim();
    if (name.isEmpty) return;

    final carpool = Provider.of<CarpoolMatrixService>(context, listen: false);
    try {
      final circle = await carpool.createCircleForOrg(
        _orgSpaceId(_selectedOrg!),
        name,
        _circleAddressController.text.trim(),
      );

      _circleNameController.clear();
      _circleAddressController.clear();
      await _loadOrgDetails(_selectedOrg!.orgId);

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Created Carpool Circle "${circle.name}"!')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error creating circle: $e')),
        );
      }
    }
  }

  Future<void> _handleRegisterAsDriver() async {
    final circle = _selectedCircle;
    if (circle == null) return;
    final carpool = Provider.of<CarpoolMatrixService>(context, listen: false);
    final session = Provider.of<MatrixSessionService>(context, listen: false);

    try {
      await carpool.registerPotentialDriver(
        _circleRoomId(circle),
        session.userId,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Registered ${session.userId} as a potential driver in ${circle.name}.',
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to register driver: $e')),
        );
      }
    }
  }

  Future<void> _handleToggleParticipant(String memberId) async {
    if (_selectedOrg == null) return;
    final db = Provider.of<DatabaseService>(context, listen: false);
    final carpool = Provider.of<CarpoolMatrixService>(context, listen: false);

    final circleRoomId =
        _selectedCircle != null ? _circleRoomId(_selectedCircle!) : '';

    try {
      final isParticipant = _orgParticipants.any((p) => p.memberId == memberId);
      if (isParticipant) {
        await db.deleteOrgParticipant(_selectedOrg!.orgId, memberId);
      } else {
        await db.insertOrgParticipant(
          OrganizationParticipant(
            id: '${_selectedOrg!.orgId}_$memberId',
            orgId: _selectedOrg!.orgId,
            memberId: memberId,
            circleId: _selectedCircle?.circleId ?? '',
            circleRoomId: circleRoomId,
          ),
        );
      }

      final updated = await db.getOrgParticipants(_selectedOrg!.orgId);
      if (circleRoomId.isNotEmpty) {
        await carpool.publishOrgParticipants(
          circleRoomId: circleRoomId,
          scheduleId: _selectedOrg!.orgId,
          participants: updated,
        );
      }
      await _loadOrgDetails(_selectedOrg!.orgId);
    } catch (e) {
      _showErrorSnackBar('Failed to update participants: $e');
    }
  }

  Future<void> _handleSendChatMessage() async {
    final text = _chatMessageController.text.trim();
    final roomId = _selectedCircle != null
        ? _circleRoomId(_selectedCircle!)
        : (_selectedOrg != null ? _orgSpaceId(_selectedOrg!) : '');
    if (text.isEmpty || roomId.isEmpty) return;

    final carpool = Provider.of<CarpoolMatrixService>(context, listen: false);
    final session = Provider.of<MatrixSessionService>(context, listen: false);
    final senderName =
        session.userId.isNotEmpty ? session.userId : 'Family Admin';

    try {
      await carpool.sendChatMessage(
        roomId: roomId,
        content: text,
        senderName: senderName,
        scheduleId: _selectedOrg?.orgId,
      );
      _chatMessageController.clear();
      await _loadChatMessages(roomId);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not send message: $e')),
        );
      }
    }
  }

  void _handleShareOnboarding() {
    final roomId = _selectedCircle != null
        ? _circleRoomId(_selectedCircle!)
        : (_selectedOrg != null ? _orgSpaceId(_selectedOrg!) : '');
    final roomTitle =
        _selectedCircle?.name ?? _selectedOrg?.name ?? 'Carpool Group';
    if (roomId.isEmpty) return;

    final carpool = Provider.of<CarpoolMatrixService>(context, listen: false);
    final shareUri = carpool.generateCircleShareUri(roomId, roomTitle);

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Onboarding Link & QR ($roomTitle)'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Share this matrix.to link with families for self-service onboarding:',
            ),
            const SizedBox(height: 12),
            SelectableText(
              shareUri,
              style: const TextStyle(
                fontWeight: FontWeight.bold,
                fontSize: 13,
                color: Colors.blue,
              ),
            ),
            const SizedBox(height: 16),
            const Row(
              children: [
                Icon(Icons.qr_code_2, size: 48),
                SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'QR Code representation ready for scanning on mobile devices.',
                    style: TextStyle(fontSize: 12),
                  ),
                ),
              ],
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

  Future<void> _handleApproveKnock(KnockRequest knock) async {
    if (_selectedOrg == null) return;
    final carpool = Provider.of<CarpoolMatrixService>(context, listen: false);
    try {
      await carpool.approveKnock(_orgSpaceId(_selectedOrg!), knock.userId);
      await _loadOrgDetails(_selectedOrg!.orgId);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Approved join request from ${knock.userId}')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to approve request: $e')),
        );
      }
    }
  }

  Future<void> _handleRejectKnock(KnockRequest knock) async {
    if (_selectedOrg == null) return;
    final carpool = Provider.of<CarpoolMatrixService>(context, listen: false);
    try {
      await carpool.rejectKnock(
        _orgSpaceId(_selectedOrg!),
        knock.userId,
        reason: 'Rejected by moderator',
      );
      await _loadOrgDetails(_selectedOrg!.orgId);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Rejected join request from ${knock.userId}')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to reject request: $e')),
        );
      }
    }
  }

  Future<void> _handleSyncIcalUrl() async {
    final org = _selectedOrg;
    if (org == null) return;
    final feedUrl = org.icalFeedUrl.trim();
    if (feedUrl.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('No iCal URL configured for this Organization.'),
        ),
      );
      return;
    }

    final carpool = Provider.of<CarpoolMatrixService>(context, listen: false);
    setState(() => _isSyncingIcal = true);
    IcalCorsBlockedException? corsBlocked;
    try {
      final count = await carpool.syncIcalUrlOnDemand(
        orgSpaceId: _orgSpaceId(org),
        scheduleId: org.orgId,
        feedUrl: feedUrl,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Synced $count event(s) from iCal URL.')),
        );
      }
    } on IcalCorsBlockedException catch (e) {
      corsBlocked = e;
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('iCal sync failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isSyncingIcal = false);
    }

    if (corsBlocked != null && mounted) {
      final uploadNow = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.cloud_off, color: Colors.orange),
              SizedBox(width: 8),
              Expanded(child: Text('Direct Calendar Fetch Blocked')),
            ],
          ),
          content: Text(
            '${corsBlocked!.message}\n\nWould you like to upload a downloaded .ics file instead?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            ElevatedButton.icon(
              onPressed: () => Navigator.pop(ctx, true),
              icon: const Icon(Icons.upload_file),
              label: const Text('Upload .ics File'),
            ),
          ],
        ),
      );
      if (uploadNow == true && mounted) {
        await _handleUploadIcsFile();
      }
    }
  }

  Future<void> _handleUploadIcsFile() async {
    final org = _selectedOrg;
    if (org == null) return;

    try {
      final file = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: const ['ics'],
      );
      if (file == null) return;

      final bytes = await file.readAsBytes();
      final icsContent = utf8.decode(bytes, allowMalformed: true);
      if (!mounted) return;

      final carpool = Provider.of<CarpoolMatrixService>(context, listen: false);
      final count = await carpool.importIcsContent(
        orgSpaceId: _orgSpaceId(org),
        scheduleId: org.orgId,
        icsContent: icsContent,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Imported $count event(s) from ${file.name}.'),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to import .ics file: $e')),
        );
      }
    }
  }

  void _handleOpenPiiConsentSheet() {
    final circle = _selectedCircle;
    if (circle == null) return;
    showPiiConsentSheet(
      context: context,
      familyRoomId: _familyRoomId ?? '',
      circleRoomId: _circleRoomId(circle),
      circleName: circle.name,
    );
  }

  void _handleInviteDialog() {
    final org = _selectedOrg;
    if (org == null) return;
    final roomId = _selectedCircle != null
        ? _circleRoomId(_selectedCircle!)
        : _orgSpaceId(org);
    final roomTitle = _selectedCircle?.name ?? org.name;

    showDialog<String>(
      context: context,
      builder: (_) => _InviteMemberDialog(roomTitle: roomTitle),
    ).then((target) {
      if (target != null && target.isNotEmpty && mounted) {
        unawaited(_sendInviteToTarget(roomId, roomTitle, target));
      }
    });
  }

  void _handlePromoteLeaderDialog() {
    final roomId = _selectedCircle != null
        ? _circleRoomId(_selectedCircle!)
        : (_selectedOrg != null ? _orgSpaceId(_selectedOrg!) : '');
    if (roomId.isEmpty) return;

    final carpool = Provider.of<CarpoolMatrixService>(context, listen: false);
    showDialog<String>(
      context: context,
      builder: (_) => _PromoteLeaderDialog(
        roomId: roomId,
        carpool: carpool,
      ),
    ).then((promotedUser) {
      if (promotedUser != null && promotedUser.isNotEmpty && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Granted Co-Coordinator power level to $promotedUser',
            ),
          ),
        );
      }
    });
  }

  Future<void> _sendInviteToTarget(
    String roomId,
    String roomTitle,
    String input,
  ) async {
    final carpool = Provider.of<CarpoolMatrixService>(context, listen: false);
    if (input.contains('@') && !input.startsWith('@')) {
      final mailtoUrl = carpool.generateEmailInviteLink(
        roomId,
        roomTitle,
        input,
      );
      if (mounted) {
        showDialog(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Send Email Invitation'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Invitation email generated for $input:'),
                const SizedBox(height: 12),
                SelectableText(
                  mailtoUrl,
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 12,
                  ),
                ),
                const SizedBox(height: 12),
                const Text(
                  'Send this mailto link or copy the join URL to send via email.',
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('OK'),
              ),
            ],
          ),
        );
      }
    } else {
      try {
        await carpool.inviteMember(roomId, input);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Matrix room invitation sent to $input!')),
          );
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Invite failed: $e')),
          );
        }
      }
    }
  }

  Future<void> _handleInvite() async {
    final roomId = _selectedCircle != null
        ? _circleRoomId(_selectedCircle!)
        : (_selectedOrg != null ? _orgSpaceId(_selectedOrg!) : '');
    final roomTitle =
        _selectedCircle?.name ?? _selectedOrg?.name ?? 'Carpool Group';
    final input = _inviteController.text.trim();
    if (input.isEmpty || roomId.isEmpty) return;

    _inviteController.clear();
    await _sendInviteToTarget(roomId, roomTitle, input);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    if (_isLoading) {
      return const Center(child: CircularProgressIndicator());
    }

    return SingleChildScrollView(
      padding: const EdgeInsets.all(16.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Organizations & Carpool Circles',
            style: theme.textTheme.titleLarge?.copyWith(
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 12),

          if (_organizations.isEmpty)
            EmptyStateWidget(
              icon: Icons.corporate_fare,
              title: 'No Organizations Found',
              description:
                  'Create an Organization for your sports team, gymnastics club, or social group to manage shared schedules and carpool circles.',
              buttonText: 'Create Your First Organization',
              onButtonPressed: () {
                _orgNameController.text = 'Westside Sports Team';
                _orgIcalController.text =
                    'https://sports-club.org/calendars/u10.ics';
                _handleCreateOrg();
              },
            )
          else ...[
            // 1. Select Active Organization
            DropdownButtonFormField<String>(
              initialValue: _selectedOrg?.orgId,
              decoration: const InputDecoration(
                labelText: 'Active Organization (Shared Schedule)',
                border: OutlineInputBorder(),
                prefixIcon: Icon(Icons.domain),
              ),
              items: _organizations.map((o) {
                return DropdownMenuItem<String>(
                  value: o.orgId,
                  child: Text(o.name, overflow: TextOverflow.ellipsis),
                );
              }).toList(),
              onChanged: (val) {
                if (val != null) {
                  setState(() {
                    _selectedOrg =
                        _organizations.firstWhere((o) => o.orgId == val);
                    _orgIcalController.text = _selectedOrg!.icalFeedUrl;
                  });
                  _loadedOrgId = _selectedOrg!.orgId;
                  unawaited(
                    _loadOrgDetails(_selectedOrg!.orgId).catchError((Object e) {
                      _showErrorSnackBar('Failed to load organization: $e');
                    }),
                  );
                }
              },
            ),
            const SizedBox(height: 16),

            if (_selectedOrg != null) ...[
              // Organization Schedule Info & Calendar Sync
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16.0),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(Icons.event, color: theme.colorScheme.primary),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              '${_selectedOrg!.name} Schedule',
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'iCal URL: ${_selectedOrg!.icalFeedUrl.isNotEmpty ? _selectedOrg!.icalFeedUrl : "None set"}',
                        style: TextStyle(
                          fontSize: 12,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          ElevatedButton.icon(
                            onPressed:
                                _isSyncingIcal ? null : _handleSyncIcalUrl,
                            icon: _isSyncingIcal
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.sync),
                            label: const Text('Sync iCal URL'),
                          ),
                          OutlinedButton.icon(
                            onPressed: _handleUploadIcsFile,
                            icon: const Icon(Icons.upload_file),
                            label: const Text('Upload .ics File'),
                          ),
                        ],
                      ),
                      const Divider(height: 24),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          OutlinedButton.icon(
                            onPressed: _handleInviteDialog,
                            icon: const Icon(Icons.person_add),
                            label: const Text('Invite Member'),
                          ),
                          OutlinedButton.icon(
                            onPressed: _handlePromoteLeaderDialog,
                            icon: const Icon(Icons.admin_panel_settings),
                            label: const Text(
                              'Promote Co-Coordinator / Leadership Handoff',
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),

              // Knock Request Approval Queue
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16.0),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            Icons.how_to_reg_outlined,
                            color: theme.colorScheme.primary,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Pending Join Requests (${_pendingKnocks.length})',
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                          IconButton(
                            icon: const Icon(Icons.refresh, size: 20),
                            tooltip: 'Refresh Join Requests',
                            onPressed: () =>
                                unawaited(_loadOrgDetails(_selectedOrg!.orgId).catchError((Object e) {
                                  _showErrorSnackBar('Failed to refresh join requests: $e');
                                })),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      if (_pendingKnocks.isEmpty)
                        const Text('No pending knock requests.')
                      else
                        ..._pendingKnocks.map(
                          (knock) => ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: const Icon(Icons.person_outline),
                            title: Text(knock.displayName ?? knock.userId),
                            subtitle: Text(
                              knock.reason != null && knock.reason!.isNotEmpty
                                  ? '${knock.userId} • ${knock.reason}'
                                  : knock.userId,
                            ),
                            trailing: Wrap(
                              spacing: 4,
                              children: [
                                TextButton(
                                  onPressed: () => _handleRejectKnock(knock),
                                  child: const Text(
                                    'Reject',
                                    style: TextStyle(color: Colors.red),
                                  ),
                                ),
                                ElevatedButton(
                                  onPressed: () => _handleApproveKnock(knock),
                                  child: const Text('Approve'),
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),

              // 2. Organization Participants (Individual Family Members)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16.0),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Organization Participants (My Family)',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 8),
                      if (_allFamilyMembers.isEmpty)
                        const Text(
                          'No family members added yet. Add family members in Settings.',
                        )
                      else
                        ..._allFamilyMembers.map((member) {
                          final isParticipant = _orgParticipants
                              .any((p) => p.memberId == member.memberId);
                          return CheckboxListTile(
                            title: Text(member.name),
                            subtitle: Text(
                              '${member.isAdult ? "Adult" : "Child"} • ${member.canDrive ? "Driver" : "Rider"}',
                            ),
                            value: isParticipant,
                            onChanged: (_) =>
                                _handleToggleParticipant(member.memberId),
                          );
                        }),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),

              // 3. Carpool Circles (Subdivisions)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16.0),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Carpool Circle Subdivisions',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 8),
                      if (_carpoolCircles.isEmpty)
                        const Text(
                          'No carpool circles created under this organization yet.',
                        )
                      else ...[
                        DropdownButtonFormField<String>(
                          initialValue: _selectedCircle?.circleId,
                          decoration: const InputDecoration(
                            labelText: 'Active Carpool Circle',
                            border: OutlineInputBorder(),
                            prefixIcon: Icon(Icons.group),
                          ),
                          items: _carpoolCircles.map((c) {
                            return DropdownMenuItem<String>(
                              value: c.circleId,
                              child: Text(
                                c.name,
                                overflow: TextOverflow.ellipsis,
                              ),
                            );
                          }).toList(),
                          onChanged: (val) {
                            if (val != null) {
                              setState(() {
                                _selectedCircle = _carpoolCircles
                                    .firstWhere((c) => c.circleId == val);
                              });
                              unawaited(
                                _loadChatMessages(
                                  _circleRoomId(_selectedCircle!),
                                ).catchError((Object e) {
                                  _showErrorSnackBar(
                                    'Failed to load chat messages: $e',
                                  );
                                }),
                              );
                            }
                          },
                        ),
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            ElevatedButton.icon(
                              onPressed: _handleOpenPiiConsentSheet,
                              icon: const Icon(Icons.privacy_tip_outlined),
                              label: const Text('Manage PII Consent'),
                            ),
                            OutlinedButton.icon(
                              onPressed: _handleRegisterAsDriver,
                              icon: const Icon(Icons.directions_car_outlined),
                              label: const Text('Register Me as Driver'),
                            ),
                          ],
                        ),
                      ],
                      const SizedBox(height: 12),
                      Text(
                        'Create Circle Subdivision:',
                        style: theme.textTheme.labelLarge,
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: _circleNameController,
                        decoration: const InputDecoration(
                          labelText: 'Circle Name (e.g. Northside Carpool)',
                          border: OutlineInputBorder(),
                          prefixIcon: Icon(Icons.subdirectory_arrow_right),
                        ),
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: _circleAddressController,
                        decoration: const InputDecoration(
                          labelText: 'Pickup Address (Optional)',
                          border: OutlineInputBorder(),
                          prefixIcon: Icon(Icons.location_on),
                        ),
                      ),
                      const SizedBox(height: 12),
                      SizedBox(
                        width: double.infinity,
                        child: ElevatedButton.icon(
                          onPressed: _handleCreateCircle,
                          icon: const Icon(Icons.add),
                          label: const Text('Add Carpool Circle Subdivision'),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),

              // 4. In-App Group Messaging / Chat
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16.0),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(Icons.chat, color: theme.colorScheme.primary),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Group Chat (${_selectedCircle != null ? _selectedCircle!.name : _selectedOrg!.name})',
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Container(
                        height: 160,
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          border: Border.all(
                            color: theme.colorScheme.outlineVariant,
                          ),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: _chatMessages.isEmpty
                            ? const Center(
                                child: Text(
                                  'No messages in this chat group yet.',
                                ),
                              )
                            : ListView.builder(
                                itemCount: _chatMessages.length,
                                itemBuilder: (ctx, idx) {
                                  final msg = _chatMessages[idx];
                                  return Padding(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 4.0,
                                    ),
                                    child: RichText(
                                      text: TextSpan(
                                        style: TextStyle(
                                          color: theme.colorScheme.onSurface,
                                        ),
                                        children: [
                                          TextSpan(
                                            text: '${msg.senderName}: ',
                                            style: const TextStyle(
                                              fontWeight: FontWeight.bold,
                                            ),
                                          ),
                                          TextSpan(text: msg.content),
                                        ],
                                      ),
                                    ),
                                  );
                                },
                              ),
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _chatMessageController,
                              decoration: const InputDecoration(
                                hintText: 'Type group message...',
                                border: OutlineInputBorder(),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          IconButton.filled(
                            onPressed: _handleSendChatMessage,
                            icon: const Icon(Icons.send),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),

              // 5. Send Invite
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16.0),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Invite Family to Organization / Circle',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _inviteController,
                        decoration: const InputDecoration(
                          labelText: 'Matrix ID (@user:server) or Email',
                          border: OutlineInputBorder(),
                          prefixIcon: Icon(Icons.person_add),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: ElevatedButton.icon(
                              onPressed: _handleInvite,
                              icon: const Icon(Icons.send),
                              label: const Text('Send Invitation'),
                              style: ElevatedButton.styleFrom(
                                backgroundColor: Colors.green,
                                foregroundColor: Colors.white,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          OutlinedButton.icon(
                            onPressed: _handleShareOnboarding,
                            icon: const Icon(Icons.qr_code),
                            label: const Text('QR / Link'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ],

          const SizedBox(height: 20),
          // Create New Organization Section
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16.0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Create New Organization',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _orgNameController,
                    decoration: const InputDecoration(
                      labelText: 'Organization Name',
                      border: OutlineInputBorder(),
                      prefixIcon: Icon(Icons.business),
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _orgIcalController,
                    decoration: const InputDecoration(
                      labelText: 'Shared iCal Feed URL',
                      border: OutlineInputBorder(),
                      prefixIcon: Icon(Icons.link),
                    ),
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      onPressed: _handleCreateOrg,
                      icon: const Icon(Icons.add_business),
                      label: const Text('Create Organization'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _InviteMemberDialog extends StatefulWidget {
  final String roomTitle;

  const _InviteMemberDialog({required this.roomTitle});

  @override
  State<_InviteMemberDialog> createState() => _InviteMemberDialogState();
}

class _InviteMemberDialogState extends State<_InviteMemberDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('Invite to ${widget.roomTitle}'),
      content: TextField(
        controller: _controller,
        decoration: const InputDecoration(
          labelText: 'Matrix ID (@user:server) or Email',
          border: OutlineInputBorder(),
          prefixIcon: Icon(Icons.person_add),
        ),
        autofocus: true,
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          onPressed: () => Navigator.pop(context, _controller.text.trim()),
          child: const Text('Send Invitation'),
        ),
      ],
    );
  }
}

class _PromoteLeaderDialog extends StatefulWidget {
  final String roomId;
  final CarpoolMatrixService carpool;

  const _PromoteLeaderDialog({
    required this.roomId,
    required this.carpool,
  });

  @override
  State<_PromoteLeaderDialog> createState() => _PromoteLeaderDialogState();
}

class _PromoteLeaderDialogState extends State<_PromoteLeaderDialog> {
  final _userController = TextEditingController();
  bool _isSubmitting = false;

  @override
  void dispose() {
    _userController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final targetUser = _userController.text.trim();
    if (targetUser.isEmpty) return;

    setState(() => _isSubmitting = true);
    try {
      await widget.carpool.updateRoomPowerLevels(widget.roomId, targetUser, 50);
      if (mounted) {
        Navigator.pop(context, targetUser);
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isSubmitting = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to promote co-coordinator: $e')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Promote Co-Coordinator / Leadership Handoff'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text(
            'Enter the Matrix User ID of the member to grant moderation/admin power levels (m.room.power_levels):',
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _userController,
            decoration: const InputDecoration(
              labelText: 'Matrix User ID (@user:domain)',
              border: OutlineInputBorder(),
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: _isSubmitting ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          onPressed: _isSubmitting ? null : _submit,
          child: const Text('Grant Co-Coordinator'),
        ),
      ],
    );
  }
}
