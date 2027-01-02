import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'screens/login_screen.dart';
import 'screens/main_tab_screen.dart';
import 'services/active_drive_outbox.dart';
import 'services/active_route_room_service.dart';
import 'services/background_streaming_service.dart';
import 'services/carpool_matrix_service.dart';
import 'services/database_service.dart';
import 'services/matrix_client_factory.dart';
import 'services/matrix_gateway.dart';
import 'services/matrix_session_service.dart';
import 'services/matrix_verification_service.dart';
import 'services/pii_consent_service.dart';
import 'services/sso_redirect_helper.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  final dbService = DatabaseService();
  await dbService.initDatabase();

  final client = await createMatrixClient(clientName: 'CarpoolCoordinator');
  final gateway = SdkMatrixGateway(client);

  final ssoRedirectHelper = UriSsoRedirectHelper(
    kIsWeb
        ? Uri.base.replace(queryParameters: const {}, fragment: '')
        : Uri.parse('https://carpool.app/sso/callback'),
  );

  final sessionService = MatrixSessionService(
    gateway: gateway,
    dbService: dbService,
    ssoRedirectHelper: ssoRedirectHelper,
  );
  final verificationService = MatrixVerificationService(
    gateway: gateway,
    onCurrentDeviceDeleted: sessionService.logout,
  );
  final piiConsentService = PiiConsentService(
    gateway: gateway,
    dbService: dbService,
  );
  final carpoolMatrixService = CarpoolMatrixService(
    gateway: gateway,
    dbService: dbService,
  );

  carpoolMatrixService.onMemberLeftCircle = (circleRoomId, userId) async {
    await piiConsentService.handleDriverLeftCircle(circleRoomId, userId);
    if (userId == gateway.userId) {
      final familyRoomId = carpoolMatrixService.activeFamilyRoomId ??
          await carpoolMatrixService.hydrateActiveFamilyRoom();
      if (familyRoomId != null && familyRoomId.isNotEmpty) {
        await piiConsentService.handleFamilyLeftCircle(
          familyRoomId,
          circleRoomId,
        );
      }
    }
  };
  carpoolMatrixService.onFamilyProfileSaved = (family, members) =>
      piiConsentService.syncProfileEditsToActiveGrants(
        familyRoomId: family.familyRoomId,
        family: family,
        members: members,
      );

  final activeDriveOutbox = ActiveDriveOutbox(
    gateway: gateway,
    dbService: dbService,
  );
  final activeRouteRoomService = ActiveRouteRoomService(
    gateway: gateway,
    dbService: dbService,
    outbox: activeDriveOutbox,
  );
  final backgroundStreamingService = BackgroundStreamingService(
    activeRouteRoomService: activeRouteRoomService,
  );

  sessionService.onLoggedOut = () {
    backgroundStreamingService.resetSession();
    activeRouteRoomService.resetSession();
    activeDriveOutbox.resetSession();
    piiConsentService.resetSession();
    carpoolMatrixService.resetSession();
    verificationService.resetSession();
  };

  carpoolMatrixService.startSyncIngestion();
  piiConsentService.startGrantSyncIngestion();

  await sessionService.loadSession();
  if (sessionService.isLoggedIn) {
    await carpoolMatrixService.hydrateActiveFamilyRoom();
  }

  var wasLoggedIn = sessionService.isLoggedIn;
  sessionService.addListener(() {
    final isLoggedIn = sessionService.isLoggedIn;
    if (isLoggedIn && !wasLoggedIn) {
      unawaited(carpoolMatrixService.hydrateActiveFamilyRoom());
    }
    wasLoggedIn = isLoggedIn;
  });

  runApp(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<DatabaseService>.value(value: dbService),
        ChangeNotifierProvider<MatrixSessionService>.value(
          value: sessionService,
        ),
        ChangeNotifierProvider<MatrixVerificationService>.value(
          value: verificationService,
        ),
        ChangeNotifierProvider<CarpoolMatrixService>.value(
          value: carpoolMatrixService,
        ),
        ChangeNotifierProvider<PiiConsentService>.value(
          value: piiConsentService,
        ),
        ChangeNotifierProvider<ActiveDriveOutbox>.value(
          value: activeDriveOutbox,
        ),
        ChangeNotifierProvider<ActiveRouteRoomService>.value(
          value: activeRouteRoomService,
        ),
        ChangeNotifierProvider<BackgroundStreamingService>.value(
          value: backgroundStreamingService,
        ),
      ],
      child: const CarpoolApp(),
    ),
  );
}

class CarpoolApp extends StatelessWidget {
  const CarpoolApp({super.key});

  @override
  Widget build(BuildContext context) {
    return Consumer<MatrixSessionService>(
      builder: (context, session, _) {
        final themeMode =
            session.themeMode == 'dark' ? ThemeMode.dark : ThemeMode.light;
        return MaterialApp(
          title: 'Carpool Coordinator',
          debugShowCheckedModeBanner: false,
          theme: ThemeData(
            useMaterial3: true,
            colorScheme: ColorScheme.fromSeed(
              seedColor: const Color(0xFF1D4ED8),
              brightness: Brightness.light,
            ),
            cardTheme: CardThemeData(
              elevation: 2,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
            ),
          ),
          darkTheme: ThemeData(
            useMaterial3: true,
            colorScheme: ColorScheme.fromSeed(
              seedColor: const Color(0xFF1D4ED8),
              brightness: Brightness.dark,
            ),
            cardTheme: CardThemeData(
              elevation: 2,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
            ),
          ),
          themeMode: themeMode,
          home: session.isLoggedIn ? const MainTabScreen() : const LoginScreen(),
        );
      },
    );
  }
}
