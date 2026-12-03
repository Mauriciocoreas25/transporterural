import 'dart:convert';
import 'package:flutter/material.dart';

import '../../core/api_client.dart';

class WalletSheet {
  static Future<void> show(BuildContext context) async {
    try {
      final res = await DriverApiClient.get('/driver/wallet');
      if (res.statusCode != 200 || !context.mounted) return;
      final data = jsonDecode(utf8.decode(res.bodyBytes));
      final balance = (data['wallet_balance'] as num).toDouble();
      final limit = (data['credit_limit'] as num).toDouble();
      final txs = (data['transactions'] as List<dynamic>?) ?? <dynamic>[];

      showModalBottomSheet(
        context: context,
        isScrollControlled: true,
        builder: (ctx) => DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.7,
          builder: (ctx, scrollCtrl) => Column(
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  children: [
                    const Text(
                      'Billetera y Movimientos',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Saldo actual: \$${balance.toStringAsFixed(2)}',
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w900,
                        color: balance >= 0 ? Colors.green : Colors.red,
                      ),
                    ),
                    Text(
                      'Límite de crédito en comisiones efectivo: -\$${limit.toStringAsFixed(2)}',
                      style: const TextStyle(
                        fontSize: 12,
                        color: Colors.black54,
                      ),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: txs.isEmpty
                    ? const Center(
                        child: Text('Aún no hay movimientos registrados.'),
                      )
                    : ListView.separated(
                        controller: scrollCtrl,
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        itemCount: txs.length,
                        separatorBuilder: (_, _) => const Divider(height: 1),
                        itemBuilder: (_, i) {
                          final t = txs[i] as Map<String, dynamic>;
                          final amt = (t['amount'] as num).toDouble();
                          final balAfter = (t['balance_after'] as num)
                              .toDouble();
                          return ListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(
                              t['tx_label'].toString(),
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                                fontSize: 14,
                              ),
                            ),
                            subtitle: Text(
                              '${t['notes'] ?? ''} • Saldo: \$${balAfter.toStringAsFixed(2)}',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            trailing: Text(
                              '${amt >= 0 ? '+' : ''}\$${amt.toStringAsFixed(2)}',
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                color: amt >= 0 ? Colors.green : Colors.red,
                              ),
                            ),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      );
    } catch (_) {}
  }
}
