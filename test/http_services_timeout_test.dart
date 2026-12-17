import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:proc_dynamic_sirweb/services/deploy_ticket_service.dart';
import 'package:proc_dynamic_sirweb/services/note_service.dart';
import 'package:proc_dynamic_sirweb/services/plantilla_service.dart';
import 'package:proc_dynamic_sirweb/services/sirweb_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  tearDown(() {
    DeployTicketService.setHttpClientForTesting(null);
    DeployTicketService.requestTimeout = const Duration(seconds: 20);
    NoteService.setHttpClientForTesting(null);
    NoteService.requestTimeout = const Duration(seconds: 20);
    PlantillaService.setHttpClientForTesting(null);
    PlantillaService.requestTimeout = const Duration(seconds: 20);
  });

  test(
    'DeployTicketService.search traduce TimeoutException a SirwebConnectionException',
    () async {
      final neverCompletes = Completer<http.Response>();
      DeployTicketService.requestTimeout = const Duration(milliseconds: 50);
      DeployTicketService.setHttpClientForTesting(
        MockClient((_) => neverCompletes.future),
      );

      await expectLater(
        DeployTicketService.instance.search(),
        throwsA(
          isA<SirwebConnectionException>().having(
            (e) => e.message,
            'message',
            contains('Tiempo de espera agotado'),
          ),
        ),
      );
    },
  );

  test('NoteService.search lanza TimeoutException si excede timeout', () async {
    final neverCompletes = Completer<http.Response>();
    NoteService.requestTimeout = const Duration(milliseconds: 50);
    NoteService.setHttpClientForTesting(
      MockClient((_) => neverCompletes.future),
    );

    await expectLater(
      NoteService.instance.search(requestingUser: 'TEST'),
      throwsA(isA<TimeoutException>()),
    );
  });

  test('PlantillaService.search lanza TimeoutException si excede timeout', () async {
    final neverCompletes = Completer<http.Response>();
    PlantillaService.requestTimeout = const Duration(milliseconds: 50);
    PlantillaService.setHttpClientForTesting(
      MockClient((_) => neverCompletes.future),
    );

    await expectLater(
      PlantillaService.instance.search(),
      throwsA(isA<TimeoutException>()),
    );
  });
}
