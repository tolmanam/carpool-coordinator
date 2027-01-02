import 'package:carpool_coordinator/screens/login_screen.dart';
import 'package:carpool_coordinator/services/database_service.dart';
import 'package:carpool_coordinator/services/matrix_session_service.dart';
import 'package:carpool_coordinator/services/sso_redirect_helper.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/fake_matrix_gateway.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
    SharedPreferences.setMockInitialValues({});
  });

  group('LoginScreen Widget Tests', () {
    late DatabaseService dbService;
    late FakeMatrixGateway gateway;
    late MatrixSessionService sessionService;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      dbService = DatabaseService();
      await dbService.initDatabase(inMemoryPath: inMemoryDatabasePath);
      gateway = FakeMatrixGateway();
      sessionService = MatrixSessionService(
        gateway: gateway,
        dbService: dbService,
        ssoRedirectHelper: UriSsoRedirectHelper(
          Uri.parse('https://carpool.app/sso/callback'),
        ),
      );
    });

    tearDown(() async {
      sessionService.dispose();
      gateway.dispose();
      await dbService.db.close();
    });

    Widget createWidgetUnderTest() {
      return ChangeNotifierProvider<MatrixSessionService>.value(
        value: sessionService,
        child: const MaterialApp(
          home: LoginScreen(),
        ),
      );
    }

    testWidgets('LoginScreen renders clean inputs without prefilled credentials', (WidgetTester tester) async {
      await tester.pumpWidget(createWidgetUnderTest());
      await tester.pumpAndSettle();

      expect(find.text('Carpool Coordinator'), findsOneWidget);

      final usernameField = find.widgetWithText(TextField, 'Username or Matrix ID');
      expect(usernameField, findsOneWidget);
      final TextField userTextWidget = tester.widget(usernameField);
      expect(userTextWidget.controller?.text, isEmpty);

      final passwordField = find.widgetWithText(TextField, 'Password');
      expect(passwordField, findsOneWidget);
      final TextField passTextWidget = tester.widget(passwordField);
      expect(passTextWidget.controller?.text, isEmpty);
      expect(passTextWidget.obscureText, isTrue);

      expect(find.text('matrix.org'), findsOneWidget);
      expect(find.text('Custom Server'), findsOneWidget);
    });

    testWidgets('Toggling password visibility switches obscureText', (WidgetTester tester) async {
      await tester.pumpWidget(createWidgetUnderTest());
      await tester.pumpAndSettle();

      final visibilityBtn = find.byIcon(Icons.visibility_off);
      expect(visibilityBtn, findsOneWidget);

      await tester.tap(visibilityBtn);
      await tester.pumpAndSettle();

      expect(find.byIcon(Icons.visibility), findsOneWidget);
    });

    testWidgets('Selecting Custom Server reveals custom homeserver field', (WidgetTester tester) async {
      await tester.pumpWidget(createWidgetUnderTest());
      await tester.pumpAndSettle();

      await tester.tap(find.text('Custom Server'));
      await tester.pumpAndSettle();

      expect(find.widgetWithText(TextField, 'Homeserver URL'), findsOneWidget);
    });

    testWidgets('entering a Matrix ID auto-detects host and port', (tester) async {
      await tester.pumpWidget(createWidgetUnderTest());
      await tester.enterText(
        find.widgetWithText(TextField, 'Username or Matrix ID'),
        '@alice:synapse.local:8448',
      );
      await tester.pumpAndSettle();
      final customChip = tester.widget<ChoiceChip>(
        find.widgetWithText(ChoiceChip, 'Custom Server'),
      );
      expect(customChip.selected, isTrue);
      expect(find.widgetWithText(TextField, 'Homeserver URL'), findsOneWidget);
      final field = tester.widget<TextField>(
        find.widgetWithText(TextField, 'Homeserver URL'),
      );
      expect(field.controller?.text, 'https://synapse.local:8448');
    });

    testWidgets('SSO button lists identity providers and logs in with token', (tester) async {
      gateway.configuredLoginFlows = [
        {
          'type': 'm.login.sso',
          'identity_providers': [
            {'id': 'google', 'name': 'Google'},
            {'id': 'github', 'name': 'GitHub'},
          ],
        },
      ];
      gateway.nextTokenUserId = '@sso_alice:matrix.org';

      await tester.pumpWidget(createWidgetUnderTest());
      await tester.pumpAndSettle();
      final ssoButton = find.text('Single Sign-On (SSO / OIDC)');
      await tester.ensureVisible(ssoButton);
      await tester.tap(ssoButton);
      await tester.pumpAndSettle();
      expect(find.text('Google'), findsOneWidget);
      expect(find.text('GitHub'), findsOneWidget);

      await tester.tap(find.text('Google'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(TextField, 'Enter login token'), findsOneWidget);
      await tester.enterText(
        find.widgetWithText(TextField, 'Enter login token'),
        'https://carpool.app/sso/callback?loginToken=tok_from_url',
      );
      await tester.tap(find.text('Sign In with Token'));
      await tester.pumpAndSettle();

      expect(sessionService.isLoggedIn, isTrue);
      expect(sessionService.userId, '@sso_alice:matrix.org');
    });

    testWidgets('entering a plain username keeps matrix.org selected and does not switch to Custom Server', (tester) async {
      await tester.pumpWidget(createWidgetUnderTest());
      await tester.enterText(
        find.widgetWithText(TextField, 'Username or Matrix ID'),
        'john.doe',
      );
      await tester.pumpAndSettle();

      final matrixOrgChip = tester.widget<ChoiceChip>(
        find.widgetWithText(ChoiceChip, 'matrix.org'),
      );
      expect(matrixOrgChip.selected, isTrue);

      final customChip = tester.widget<ChoiceChip>(
        find.widgetWithText(ChoiceChip, 'Custom Server'),
      );
      expect(customChip.selected, isFalse);
      expect(find.text('Homeserver URL'), findsNothing);
    });

    testWidgets('SSO button shows snackbar when unsupported', (tester) async {
      gateway.configuredLoginFlows = [
        {'type': 'm.login.password'},
      ];

      await tester.pumpWidget(createWidgetUnderTest());
      await tester.pumpAndSettle();

      final ssoButton = find.text('Single Sign-On (SSO / OIDC)');
      await tester.ensureVisible(ssoButton);
      await tester.tap(ssoButton);
      await tester.pumpAndSettle();

      expect(
        find.text('SSO is not available or supported by this homeserver.'),
        findsOneWidget,
      );
      expect(find.byType(AlertDialog), findsNothing);
    });

    testWidgets('debounced custom-homeserver flow status row displays flow status', (tester) async {
      // 1. Password login available
      gateway.configuredLoginFlows = [
        {'type': 'm.login.password'},
      ];
      await tester.pumpWidget(createWidgetUnderTest());
      await tester.tap(find.text('Custom Server'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, 'Homeserver URL'),
        'https://custom.matrix',
      );
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pumpAndSettle();
      expect(find.text('Password login available'), findsOneWidget);

      // 2. SSO available
      gateway.configuredLoginFlows = [
        {'type': 'm.login.sso'},
      ];
      await tester.enterText(
        find.widgetWithText(TextField, 'Homeserver URL'),
        'https://sso.matrix',
      );
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pumpAndSettle();
      expect(find.text('SSO available'), findsOneWidget);

      // 3. Server unreachable
      gateway.throwCorsOnNextRequest = true;
      await tester.enterText(
        find.widgetWithText(TextField, 'Homeserver URL'),
        'https://unreachable.matrix',
      );
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pumpAndSettle();
      expect(find.text('Server unreachable'), findsOneWidget);
    });
  });
}
