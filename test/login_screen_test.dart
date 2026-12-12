import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:carpool_coordinator/screens/login_screen.dart';
import 'package:carpool_coordinator/services/matrix_service.dart';
import 'package:carpool_coordinator/services/database_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('LoginScreen Widget Tests', () {
    late DatabaseService dbService;
    late MatrixService matrixService;

    setUp(() async {
      dbService = DatabaseService();
      await dbService.initDatabase(inMemoryPath: inMemoryDatabasePath);
      matrixService = MatrixService(dbService: dbService);
      matrixService.toggleOfflineMode(true);
    });

    Widget createWidgetUnderTest() {
      return ChangeNotifierProvider<MatrixService>.value(
        value: matrixService,
        child: const MaterialApp(
          home: LoginScreen(),
        ),
      );
    }

    testWidgets('LoginScreen renders clean inputs without prefilled credentials', (WidgetTester tester) async {
      await tester.pumpWidget(createWidgetUnderTest());
      await tester.pumpAndSettle();

      // Ensure title is present
      expect(find.text('Carpool Coordinator'), findsOneWidget);

      // Verify username and password fields start empty
      final usernameField = find.widgetWithText(TextField, 'Username or Matrix ID');
      expect(usernameField, findsOneWidget);
      final TextField userTextWidget = tester.widget(usernameField);
      expect(userTextWidget.controller?.text, isEmpty);

      final passwordField = find.widgetWithText(TextField, 'Password');
      expect(passwordField, findsOneWidget);
      final TextField passTextWidget = tester.widget(passwordField);
      expect(passTextWidget.controller?.text, isEmpty);
      expect(passTextWidget.obscureText, isTrue);

      // Verify homeserver default toggle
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

      // Tap Custom Server
      await tester.tap(find.text('Custom Server'));
      await tester.pumpAndSettle();

      expect(find.widgetWithText(TextField, 'Homeserver URL'), findsOneWidget);
    });
  });
}
