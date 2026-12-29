import 'package:digital_dive_inventory_mobile/inventory_api.dart';
import 'package:digital_dive_inventory_mobile/main.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'inventory_api_test.dart' show FixtureTransport, fixtureJson, successfulLogin;

void main() {
  testWidgets('restricted login, real product list, sign-out',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(430, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final transport = FixtureTransport([
      ...successfulLogin(['products.View']),
      fixtureJson({
        'items': [
          {'id': 1, 'name': 'Synthetic test product', 'salePrice': 11.25}
        ],
        'page': 1,
        'hasMore': false
      }),
      const InventoryResponse(302, '', 'text/html'),
    ]);

    await tester.pumpWidget(DigitalDiveInventoryApp(
        apiFactory: (server) => InventoryApi(server, transport: transport)));
    await tester.enterText(find.byKey(const ValueKey('login')), 'fixture-user');
    await tester.enterText(find.byKey(const ValueKey('password')), 'fixture-pass');
    await tester.ensureVisible(find.byKey(const ValueKey('signIn')));
    await tester.tap(find.byKey(const ValueKey('signIn')));
    await tester.pumpAndSettle();

    expect(find.text('Your Inventory workspace'), findsOneWidget);
    expect(find.text('Open web POS'), findsNothing);
    expect(find.widgetWithText(NavigationDestination, 'Stock'), findsNothing);
    expect(find.widgetWithText(NavigationDestination, 'Sales'), findsNothing);
    await tester.tap(find.widgetWithText(NavigationDestination, 'Products'));
    await tester.pumpAndSettle();
    expect(find.text('Synthetic test product'), findsOneWidget);
    expect(find.text('Sale price: 11.25'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('signOut')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('signIn')), findsOneWidget);
    expect(find.text('Synthetic test product'), findsNothing);
    expect(transport.closed, isTrue);
  });

  testWidgets('403 after sign-in removes all previous workspace state',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(430, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final transport = FixtureTransport([
      ...successfulLogin(['stock.View']),
      const InventoryResponse(403, '', 'text/plain'),
    ]);
    await tester.pumpWidget(DigitalDiveInventoryApp(
        apiFactory: (server) => InventoryApi(server, transport: transport)));
    await tester.enterText(find.byKey(const ValueKey('login')), 'fixture');
    await tester.enterText(find.byKey(const ValueKey('password')), 'fixture');
    await tester.ensureVisible(find.byKey(const ValueKey('signIn')));
    await tester.tap(find.byKey(const ValueKey('signIn')));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(NavigationDestination, 'Stock'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('signIn')), findsOneWidget);
    expect(find.text('Your Inventory workspace'), findsNothing);
    expect(find.textContaining('Access denied'), findsOneWidget);
  });
}
