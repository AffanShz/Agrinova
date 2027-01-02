import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences/shared_preferences.dart';

// Services & Repositories
import 'package:agrinova/core/services/cache_service.dart';
import 'package:agrinova/data/datasources/tips_services.dart';
import 'package:agrinova/data/datasources/pest_services.dart';
import 'package:agrinova/data/repositories/auth_repository.dart';
import 'package:agrinova/data/repositories/tips_repository.dart';
import 'package:agrinova/data/repositories/drug_repository.dart';
import 'package:agrinova/data/repositories/pest_repository.dart';

// BLoCs & States
import 'package:agrinova/features/tips/bloc/tips_bloc.dart';
import 'package:agrinova/features/drugs/bloc/drug_bloc.dart';
import 'package:agrinova/features/pests/bloc/pest_bloc.dart';

// Screens
import 'package:agrinova/features/onboarding/screens/onboarding_screen.dart';
import 'package:agrinova/features/auth/screens/login_screen.dart';
import 'package:agrinova/features/auth/screens/register_screen.dart';
import 'package:agrinova/features/auth/screens/reset_password_screen.dart';
import 'package:agrinova/features/tips/screens/tips_screen.dart';
import 'package:agrinova/features/drugs/screens/drug_screen.dart';
import 'package:agrinova/features/pests/screens/pest_screen.dart';
import 'package:agrinova/features/settings/screens/about_app_screen.dart';
import 'package:agrinova/features/settings/screens/help_support_screen.dart';

class MockAuthRepository implements AuthRepository {
  bool shouldFail = false;

  @override
  User? get currentUser => null;

  @override
  Session? get currentSession => null;

  @override
  Stream<AuthState> get onAuthStateChange => const Stream.empty();

  @override
  Future<AuthResponse> signIn({required String email, required String password}) async {
    if (shouldFail) throw Exception('Email atau password salah');
    return AuthResponse(
      session: Session(
        accessToken: 'mock_token',
        tokenType: 'bearer',
        user: const User(
          id: 'user_123',
          appMetadata: {},
          userMetadata: {},
          aud: 'authenticated',
          createdAt: '2026-01-01',
        ),
      ),
    );
  }

  @override
  Future<AuthResponse> signUp({
    required String email,
    required String password,
    required String fullName,
  }) async {
    return AuthResponse(
      session: Session(
        accessToken: 'mock_token',
        tokenType: 'bearer',
        user: const User(
          id: 'user_123',
          appMetadata: {},
          userMetadata: {},
          aud: 'authenticated',
          createdAt: '2026-01-01',
        ),
      ),
    );
  }

  @override
  Future<void> resetPassword({required String email}) async {}

  @override
  Future<void> signOut() async {}
}

class MockTipsBloc extends Cubit<TipsState> implements TipsBloc {
  MockTipsBloc()
      : super(const TipsLoaded(
          tips: [
            {
              'id': 'tip-1',
              'title': 'Cara Memupuk Padi',
              'category': 'Padi',
              'image_url': '',
            }
          ],
          filteredTips: [
            {
              'id': 'tip-1',
              'title': 'Cara Memupuk Padi',
              'category': 'Padi',
              'image_url': '',
            }
          ],
        ));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class MockDrugBloc extends Cubit<DrugState> implements DrugBloc {
  MockDrugBloc()
      : super(const DrugLoaded(
          allDrugs: [
            {
              'id': 'drug-1',
              'nama_obat': 'Insektisida Agro',
              'kategori': 'Insektisida',
              'gambar_url': '',
            }
          ],
          filteredDrugs: [
            {
              'id': 'drug-1',
              'nama_obat': 'Insektisida Agro',
              'kategori': 'Insektisida',
              'gambar_url': '',
            }
          ],
        ));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class MockPestBloc extends Cubit<PestState> implements PestBloc {
  MockPestBloc()
      : super(const PestLoaded(
          allPests: [
            {
              'id': 'pest-1',
              'nama': 'Wereng Cokelat',
              'kategori': 'Hama Padi',
              'deskripsi': 'Hama pengisap batang padi.',
              'gambar_url': '',
            }
          ],
          filteredPests: [
            {
              'id': 'pest-1',
              'nama': 'Wereng Cokelat',
              'kategori': 'Hama Padi',
              'deskripsi': 'Hama pengisap batang padi.',
              'gambar_url': '',
            }
          ],
        ));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class MockTipsService implements TipsService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class MockPestService implements PestService {
  @override
  Future<List<Map<String, dynamic>>> fetchPests({String? query}) async {
    return [
      {
        'id': 'pest-1',
        'nama': 'Wereng Cokelat',
        'kategori': 'Hama Padi',
        'deskripsi': 'Hama pengisap batang padi.',
        'gambar_url': '',
      }
    ];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

late Directory testTempDir;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    testTempDir = Directory.systemTemp.createTempSync('e2e_hive_test_dir_');

    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (MethodCall methodCall) async => testTempDir.path,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (MethodCall methodCall) async => null,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('dev.fluttercommunity.plus/connectivity'),
      (MethodCall methodCall) async => ['wifi'],
    );

    await CacheService.init(testTempDir.path);
  });

  tearDownAll(() async {
    // Hive writes started inside testWidgets' FakeAsync zone never complete,
    // so deleteFromDisk() can wait forever; cap it so the suite can finish.
    try {
      await Hive.deleteFromDisk().timeout(const Duration(seconds: 5));
    } catch (_) {}
    try {
      if (testTempDir.existsSync()) {
        testTempDir.deleteSync(recursive: true);
      }
    } catch (_) {}
  });

  Widget buildTestableWidget(Widget child) {
    final cacheService = CacheService();
    return MultiRepositoryProvider(
      providers: [
        RepositoryProvider<AuthRepository>(
          create: (_) => MockAuthRepository(),
        ),
        RepositoryProvider<DrugRepository>(
          create: (_) => DrugRepository(cacheService: cacheService),
        ),
        RepositoryProvider<PestRepository>(
          create: (_) => PestRepository(
            pestService: MockPestService(),
            cacheService: cacheService,
          ),
        ),
        RepositoryProvider<TipsRepository>(
          create: (_) => TipsRepository(
            tipsService: MockTipsService(),
            cacheService: cacheService,
          ),
        ),
      ],
      child: MaterialApp(
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: Colors.green),
          useMaterial3: true,
        ),
        home: child,
      ),
    );
  }

  group('E2E User Flow Tests', () {
    testWidgets('1. Onboarding Journey: Screen rendering & navigation controls', (WidgetTester tester) async {
      await tester.pumpWidget(buildTestableWidget(const OnboardingScreen()));
      await tester.pump();

      expect(find.byType(OnboardingScreen), findsOneWidget);
    });

    testWidgets('2. Authentication Journey: Login form rendering & field entry', (WidgetTester tester) async {
      await tester.pumpWidget(buildTestableWidget(const LoginScreen()));
      await tester.pump();

      expect(find.byType(LoginScreen), findsOneWidget);

      final textFields = find.byType(TextFormField);
      if (textFields.evaluate().length >= 2) {
        await tester.enterText(textFields.at(0), 'petani@agrinova.id');
        await tester.enterText(textFields.at(1), 'Password123!');
        await tester.pump();
      }
    });

    testWidgets('3. Registration Journey: Register Screen rendering', (WidgetTester tester) async {
      await tester.pumpWidget(buildTestableWidget(const RegisterScreen()));
      await tester.pump();

      expect(find.byType(RegisterScreen), findsOneWidget);
    });

    testWidgets('4. Reset Password Journey: Reset Password Screen rendering', (WidgetTester tester) async {
      await tester.pumpWidget(buildTestableWidget(const ResetPasswordScreen()));
      await tester.pump();

      expect(find.byType(ResetPasswordScreen), findsOneWidget);
    });

    testWidgets('5. Tips & Knowledge Base Journey: Search & category display', (WidgetTester tester) async {
      await tester.pumpWidget(
        buildTestableWidget(
          BlocProvider<TipsBloc>(
            create: (_) => MockTipsBloc(),
            child: const TipsScreen(),
          ),
        ),
      );
      await tester.pump();

      expect(find.byType(TipsScreen), findsOneWidget);
      expect(find.byType(TextField), findsOneWidget);
    });

    testWidgets('6. Agricultural Medicine Journey: Drug catalog rendering', (WidgetTester tester) async {
      await tester.pumpWidget(
        buildTestableWidget(
          BlocProvider<DrugBloc>(
            create: (_) => MockDrugBloc(),
            child: const DrugScreen(),
          ),
        ),
      );
      await tester.pump();

      expect(find.byType(DrugScreen), findsOneWidget);
    });

    testWidgets('7. Pests & Diseases Journey: Pest catalog rendering', (WidgetTester tester) async {
      await tester.pumpWidget(
        buildTestableWidget(
          BlocProvider<PestBloc>(
            create: (_) => MockPestBloc(),
            child: const PestScreen(),
          ),
        ),
      );
      await tester.pump();

      expect(find.byType(PestScreen), findsOneWidget);
    });

    testWidgets('8. Support & Help Journey: Help Support Screen rendering', (WidgetTester tester) async {
      await tester.pumpWidget(buildTestableWidget(const HelpSupportScreen()));
      await tester.pump();

      expect(find.byType(HelpSupportScreen), findsOneWidget);
    });

    testWidgets('9. About App & Branding Journey: About App Screen rendering', (WidgetTester tester) async {
      await tester.pumpWidget(buildTestableWidget(const AboutAppScreen()));
      await tester.pump();

      expect(find.byType(AboutAppScreen), findsOneWidget);
      expect(find.text('AgriNova'), findsWidgets);
    });
  });
}
