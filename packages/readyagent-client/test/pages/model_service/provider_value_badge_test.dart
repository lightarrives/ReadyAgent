import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:readyagent_client/pages/model_service/model_service_page.dart';
import 'package:readyagent_client/pages/model_service/models/ai_endpoint_type.dart';
import 'package:readyagent_client/pages/model_service/models/ai_provider_config.dart';
import 'package:readyagent_client/pages/model_service/models/catalog_entry.dart';
import 'package:readyagent_client/pages/model_service/services/model_catalog_loader.dart';
import 'package:readyagent_client/pages/model_service/services/provider_row_order.dart';

void main() {
  const bee = CatalogProviderEntry(
    id: 'beebridge',
    name: 'BeeBridge',
    endpointType: AiEndpointType.openaiCompatible,
    baseUrl: 'https://api.beeaicloud.com/v1',
  );
  const saved = AiProviderConfig(
    id: 'saved',
    name: 'BeeBridge',
    catalogId: 'beebridge',
    enabled: true,
  );
  const custom = AiProviderConfig(id: 'custom', name: 'BeeBridge');

  for (final configured in [false, true]) {
    testWidgets(
        'BeeBridge badge stays next to the name, configured=$configured',
        (tester) async {
      var taps = 0;
      await tester.pumpWidget(ProviderScope(
        child: MaterialApp(
          theme: configured ? ThemeData.dark() : ThemeData.light(),
          home: Scaffold(
            body: SizedBox(
              width: 280,
              child: ModelServiceProviderListPane(
                rows: [
                  if (configured)
                    const ProviderRow.local(saved)
                  else
                    const ProviderRow.catalog(bee),
                  const ProviderRow.local(custom),
                ],
                catalog: const AsyncData(ModelCatalog(
                  providers: [bee],
                  modelsByProviderId: {},
                )),
                activeIndex: configured ? 0 : 1,
                onSelect: (_) => taps++,
              ),
            ),
          ),
        ),
      ));
      final badge = find.text('高性价比');
      final name = find.text('蜂桥 BeeBridge');
      expect(badge, findsOneWidget);
      expect(tester.getCenter(badge).dy, closeTo(tester.getCenter(name).dy, 1));
      expect(tester.getTopLeft(badge).dx,
          greaterThan(tester.getTopRight(name).dx));
      expect(tester.getTopRight(badge).dx, lessThan(250));
      await tester.tap(badge);
      await tester.pump();
      expect(taps, 1);
      await tester.enterText(find.byType(EditableText), '蜂桥');
      await tester.pumpAndSettle();
      expect(badge, findsOneWidget);
      expect(find.text('BeeBridge'), findsNothing);
    });
  }
}
