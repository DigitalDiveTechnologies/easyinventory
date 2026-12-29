import 'dart:convert';

import 'package:digital_dive_inventory_mobile/inventory_api.dart';
import 'package:flutter_test/flutter_test.dart';

class FixtureTransport implements InventoryTransport {
  FixtureTransport(this.responses);

  final List<InventoryResponse> responses;
  final List<({String method, Uri uri, Map<String, String>? form})> calls = [];
  bool closed = false;

  @override
  Future<InventoryResponse> request(String method, Uri uri,
      {Map<String, String>? form}) async {
    if (closed) throw StateError('Transport closed');
    calls.add((method: method, uri: uri, form: form));
    if (responses.isEmpty) throw StateError('Unexpected request');
    return responses.removeAt(0);
  }

  @override
  void close() => closed = true;
}

const _origin = 'https://inventory.example.test';
InventoryResponse fixtureJson(Map<String, dynamic> obj) =>
    InventoryResponse(200, jsonEncode(obj), 'application/json');

List<InventoryResponse> successfulLogin(List<String> features) => [
      const InventoryResponse(200,
          '<input value="form&amp;token" type="hidden" name="__RequestVerificationToken">',
          'text/html'),
      const InventoryResponse(302, '', 'text/html'),
      fixtureJson({
        'authenticated': true,
        'features': features,
        'antiForgeryToken': 'logout-token',
      }),
    ];

void main() {
  test('legacy missing name and date are identified, not invented', () {
    expect(ProductRow.fromJson({'id': 3, 'name': null}).name, 'Unnamed product');
    expect(SaleRow.fromJson({'id': 'x', 'date': null, 'total': 2}).date, 'Date not recorded');
    expect(() => ProductRow.fromJson({'id': 3, 'name': 99}), throwsFormatException);
  });

  test('only a bare HTTPS origin is accepted', () {
    expect(inventoryOrigin('https://inventory.example.test/').host,
        'inventory.example.test');
    for (final unsafe in [
      'http://inventory.example.test',
      'https://someone:secret@inventory.example.test',
      'https://inventory.example.test/private',
      'https://inventory.example.test/?redirect=other',
      'https://inventory.example.test/#login',
      'javascript:alert(1)',
      '',
    ]) {
      expect(() => inventoryOrigin(unsafe), throwsA(isA<InventoryException>()));
    }
  });

  test('native transport rejects a different origin before sending', () async {
    final transport = NativeInventoryTransport(inventoryOrigin(_origin));
    await expectLater(
        transport.request('GET', Uri.parse('https://other.example.test/')),
        throwsA(isA<InventoryException>()));
    transport.close();
  });

  test('CSRF sign-in and session proof, always same origin', () async {
    final transport = FixtureTransport(successfulLogin(['products.View']));
    final api = InventoryApi(_origin, transport: transport);
    final session = await api.signIn('fixture-user', 'fixture-only-password');
    expect(session.features, {'products.View'});
    expect(transport.calls.map((r) => r.uri.path), [
      '/UserManagement/Login',
      '/UserManagement/Login',
      '/InventoryMobile/Session',
    ]);
    expect(transport.calls[1].form, {
      'Login': 'fixture-user',
      'Password': 'fixture-only-password',
      '__RequestVerificationToken': 'form&token',
    });
    expect(transport.calls.every((r) => r.uri.origin == _origin), isTrue);
    expect(transport.calls[2].form, isNull);
  });

  test('login redirect is not sufficient without a licensed JSON session',
      () async {
    final transport = FixtureTransport([
      ...successfulLogin([]).take(2),
      const InventoryResponse(403, '', 'text/plain')
    ]);
    final api = InventoryApi(_origin, transport: transport);
    await expectLater(api.signIn('fixture', 'fixture'),
        throwsA(isA<InventoryException>()));
    expect(api.currentSession, isNull);
    expect(transport.closed, isTrue);
  });

  test('product page preserves omitted stock and encodes search', () async {
    final transport = FixtureTransport([
      ...successfulLogin(['products.View']),
      fixtureJson({
        'page': 1,
        'hasMore': false,
        'items': [
          {
            'id': 7,
            'name': 'Demo test fixture',
            'barcode': 'A&B',
            'salePrice': 12.25,
            'perPack': 3,
            'saleable': true
          }
        ]
      }),
    ]);
    final api = InventoryApi(_origin, transport: transport);
    await api.signIn('fixture', 'fixture');
    final page = await api.products(page: 1, q: 'A&B');
    expect(transport.calls.last.uri.queryParameters, {'page': '1', 'q': 'A&B'});
    expect(page.items.single.stock, isNull);
    expect(page.items.single.salePrice, 12.25);
    expect(page.items.single.id, '7');
  });

  test('unlicensed stock route blocked before connecting', () async {
    final transport = FixtureTransport(successfulLogin(['products.View']));
    final api = InventoryApi(_origin, transport: transport);
    await api.signIn('fixture', 'fixture');
    await expectLater(
        api.stock(page: 1),
        throwsA(
            isA<InventoryException>().having((e) => e.problem, 'problem',
                ApiProblem.forbidden)));
    expect(transport.calls.length, 3);
  });

  test('revoked permission clears session on server 403', () async {
    final transport = FixtureTransport([
      ...successfulLogin(['sales.View']),
      const InventoryResponse(403, '', 'text/plain')
    ]);
    final api = InventoryApi(_origin, transport: transport);
    await api.signIn('fixture', 'fixture');
    await expectLater(api.sales(page: 1), throwsA(isA<InventoryException>()));
    expect(api.currentSession, isNull);
    expect(transport.closed, isTrue);
  });

  test('malformed list is rejected, no invented fallback data', () async {
    final transport = FixtureTransport([
      ...successfulLogin(['products.View']),
      fixtureJson({'items': [], 'page': 1, 'hasMore': true})
    ]);
    final api = InventoryApi(_origin, transport: transport);
    await api.signIn('fixture', 'fixture');
    await expectLater(
        api.products(page: 1),
        throwsA(isA<InventoryException>().having(
            (e) => e.problem, 'problem', ApiProblem.invalidResponse)));
  });

  test('logout posts session CSRF and closes all mobile state', () async {
    final transport = FixtureTransport([
      ...successfulLogin(['products.View']),
      const InventoryResponse(302, '', 'text/html')
    ]);
    final api = InventoryApi(_origin, transport: transport);
    await api.signIn('fixture', 'fixture');
    await api.signOut();
    expect(transport.calls.last.uri.path, '/UserManagement/Logout');
    expect(transport.calls.last.form,
        {'__RequestVerificationToken': 'logout-token'});
    expect(transport.closed, isTrue);
    expect(api.currentSession, isNull);
  });

  test('remote logout failure still closes local session', () async {
    final transport = FixtureTransport([
      ...successfulLogin(['products.View']),
      const InventoryResponse(500, 'failure', 'text/plain')
    ]);
    final api = InventoryApi(_origin, transport: transport);
    await api.signIn('fixture', 'fixture');
    await expectLater(api.signOut(), throwsA(isA<InventoryException>()));
    expect(transport.closed, isTrue);
    expect(api.currentSession, isNull);
  });
}
