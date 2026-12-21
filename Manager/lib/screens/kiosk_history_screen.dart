import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:manager/db/database_helper.dart';
import 'package:manager/l10n/app_localizations.dart';
import 'package:manager/models/kiosk.dart';
import 'package:manager/models/order.dart';
import 'package:manager/services/kiosk_client/kiosk_client.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

enum _TimeRange { today, week, month, all }

enum _OrderFilter { paidOnly, alipay, wechat, manual, all }

class KioskHistoryScreen extends StatefulWidget {
  final Kiosk? kiosk;

  const KioskHistoryScreen({super.key, this.kiosk});

  @override
  State<KioskHistoryScreen> createState() => _KioskHistoryScreenState();
}

class _KioskHistoryScreenState extends State<KioskHistoryScreen> {
  final KioskClientService _kioskService = KioskClientService();

  List<Order> _orders = [];
  Map<String, double> _productCostMap = {};
  _TimeRange _timeRange = _TimeRange.today;
  _OrderFilter _orderFilter = _OrderFilter.paidOnly;
  bool _isLoading = true;
  bool _fromCacheOnly = false;
  String? _statusNotice;

  String? get _kioskCacheKey {
    final k = widget.kiosk;
    if (k == null) return null;
    if (k.deviceId != null && k.deviceId!.isNotEmpty) return k.deviceId!;
    if (k.id != null) return 'kiosk_${k.id}';
    return k.ip;
  }

  @override
  void initState() {
    super.initState();
    _fetchHistory();
  }

  Future<void> _fetchHistory() async {
    setState(() {
      _isLoading = true;
      _statusNotice = null;
    });

    final products = await DatabaseHelper.instance.getAllProducts(includeDeleted: true);
    _productCostMap = {
      for (final prod in products)
        if (prod.costPrice != null) prod.barcode: prod.costPrice!,
    };

    final kiosk = widget.kiosk;
    if (kiosk != null) {
      try {
        final remote = await _kioskService.fetchOrders(kiosk.ip, kiosk.port, kiosk.pin);
        if (remote != null) {
          final key = _kioskCacheKey ?? kiosk.ip;
          await DatabaseHelper.instance.cacheOrdersForKiosk(key, remote);
          if (mounted) {
            setState(() {
              _orders = remote;
              _fromCacheOnly = false;
              _isLoading = false;
            });
          }
          return;
        }
      } catch (_) {}
    }

    // Fallback to offline local cache
    final cached = await DatabaseHelper.instance.getCachedOrders(kioskKey: _kioskCacheKey);
    if (mounted) {
      setState(() {
        _orders = cached;
        _fromCacheOnly = true;
        _isLoading = false;
        _statusNotice = kiosk == null
            ? '当前展示本地缓存的全部终端历史订单'
            : '终端暂未连接，当前展示本地缓存订单（共 ${cached.length} 笔）';
      });
    }
  }

  List<Order> get _filteredOrders {
    final now = DateTime.now();
    final startOfToday = DateTime(now.year, now.month, now.day);
    final startOfWeek = startOfToday.subtract(const Duration(days: 6));
    final startOfMonth = DateTime(now.year, now.month, 1);

    return _orders.where((o) {
      final dt = DateTime.fromMillisecondsSinceEpoch(o.timestamp);
      switch (_timeRange) {
        case _TimeRange.today:
          if (dt.isBefore(startOfToday)) return false;
          break;
        case _TimeRange.week:
          if (dt.isBefore(startOfWeek)) return false;
          break;
        case _TimeRange.month:
          if (dt.isBefore(startOfMonth)) return false;
          break;
        case _TimeRange.all:
          break;
      }

      switch (_orderFilter) {
        case _OrderFilter.paidOnly:
          return o.isPaid;
        case _OrderFilter.alipay:
          return o.status == OrderStatus.paidAlipay;
        case _OrderFilter.wechat:
          return o.status == OrderStatus.paidWechat;
        case _OrderFilter.manual:
          return o.status == OrderStatus.paidManual;
        case _OrderFilter.all:
          return true;
      }
    }).toList();
  }

  double _computeGrossProfit(List<Order> orders) {
    var profit = 0.0;
    for (final order in orders) {
      if (!order.isPaid) continue;
      for (final item in order.items) {
        final cost = item.costPrice ?? _productCostMap[item.barcode];
        if (cost != null) {
          profit += (item.price - cost) * item.quantity;
        }
      }
    }
    return profit;
  }

  bool _hasAnyCostData(List<Order> orders) {
    for (final order in orders) {
      for (final item in order.items) {
        if (item.costPrice != null || _productCostMap.containsKey(item.barcode)) {
          return true;
        }
      }
    }
    return false;
  }

  List<({String name, int qty, double revenue})> _topProducts(List<Order> orders) {
    final qtyMap = <String, int>{};
    final revMap = <String, double>{};
    final nameMap = <String, String>{};
    for (final o in orders) {
      if (!o.isPaid) continue;
      for (final item in o.items) {
        final key = item.barcode.isNotEmpty ? item.barcode : item.name;
        nameMap[key] = item.name;
        qtyMap[key] = (qtyMap[key] ?? 0) + item.quantity;
        revMap[key] = (revMap[key] ?? 0) + item.price * item.quantity;
      }
    }
    final list = [
      for (final key in qtyMap.keys)
        (name: nameMap[key] ?? key, qty: qtyMap[key] ?? 0, revenue: revMap[key] ?? 0.0),
    ];
    list.sort((a, b) => b.qty.compareTo(a.qty));
    return list.take(10).toList();
  }

  String _statusLabel(Order order, AppLocalizations l10n) {
    switch (order.status) {
      case OrderStatus.paidAlipay:
        return l10n.paymentMethodAlipay;
      case OrderStatus.paidWechat:
        return l10n.paymentMethodWechat;
      case OrderStatus.paidManual:
        return '管理员确认';
      case OrderStatus.cancelled:
        return '已取消';
      case OrderStatus.timeout:
        return '支付超时';
      default:
        return l10n.paymentMethodPending;
    }
  }

  Color _statusColor(Order order) {
    switch (order.status) {
      case OrderStatus.paidAlipay:
        return const Color(0xFF1677FF);
      case OrderStatus.paidWechat:
        return const Color(0xFF07C160);
      case OrderStatus.paidManual:
        return Colors.teal;
      case OrderStatus.cancelled:
        return Colors.grey;
      case OrderStatus.timeout:
        return Colors.orange;
      default:
        return Colors.amber.shade800;
    }
  }

  String _escapeCsvCell(String value) {
    var safe = value;
    if (safe.isNotEmpty) {
      final first = safe[0];
      if (first == '=' || first == '+' || first == '-' || first == '@' || first == '\t' || first == '\r') {
        safe = "'$safe";
      }
    }
    if (safe.contains(',') ||
        safe.contains('"') ||
        safe.contains('\n') ||
        safe.contains('\r')) {
      return '"${safe.replaceAll('"', '""')}"';
    }
    return safe;
  }

  Future<void> _exportCsv(List<Order> orders) async {
    final buf = StringBuffer('\uFEFF');
    buf.writeln('order_id,time,status,total_amount,items');
    for (final o in orders) {
      final dt = DateFormat('yyyy-MM-dd HH:mm:ss')
          .format(DateTime.fromMillisecondsSinceEpoch(o.timestamp));
      final itemsText =
          o.items.map((i) => '${i.name}x${i.quantity}(${i.price.toStringAsFixed(2)})').join('; ');
      buf.writeln(
        [
          _escapeCsvCell(o.id),
          _escapeCsvCell(dt),
          _escapeCsvCell(o.status),
          o.totalAmount.toStringAsFixed(2),
          _escapeCsvCell(itemsText),
        ].join(','),
      );
    }

    final csv = buf.toString();
    final ts = DateFormat('yyyyMMdd_HHmmss').format(DateTime.now());
    final fileName = 'orders_$ts.csv';
    String? savedPath;
    final isDesktop =
        Platform.isMacOS || Platform.isWindows || Platform.isLinux;
    try {
      if (isDesktop) {
        final saveLocation = await getSaveLocation(
          suggestedName: fileName,
          acceptedTypeGroups: const [
            XTypeGroup(label: 'CSV 文件 (.csv)', extensions: ['csv']),
          ],
        );
        if (saveLocation == null) return;
        final file = File(saveLocation.path);
        await file.writeAsString(csv);
        savedPath = file.path;
      } else {
        final dir = await getApplicationSupportDirectory();
        final exportDir = Directory(p.join(dir.path, 'exports'));
        if (!await exportDir.exists()) {
          await exportDir.create(recursive: true);
        }
        final file = File(p.join(exportDir.path, fileName));
        await file.writeAsString(csv);
        savedPath = file.path;
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('导出对账单 CSV 失败：$e')),
      );
      return;
    }

    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('CSV 对账单已导出'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (savedPath != null) Text('保存路径：\n$savedPath'),
              const SizedBox(height: 12),
              Text('共 ${orders.length} 笔订单，可点击下方按钮复制完整 CSV 内容。'),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('关闭'),
          ),
          FilledButton.icon(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: csv));
              if (context.mounted) {
                Navigator.pop(context);
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('已复制 CSV 到剪贴板')),
                );
              }
            },
            icon: const Icon(Icons.copy),
            label: const Text('复制 CSV'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final currencyFormat = NumberFormat.currency(symbol: '¥');
    final kiosk = widget.kiosk;
    final kioskName = kiosk == null
        ? '全部终端'
        : (kiosk.name ??
            (kiosk.id != null ? l10n.kioskWithId(kiosk.id!) : l10n.kioskLabel));

    final filtered = _filteredOrders;
    final paidOrders = filtered.where((o) => o.isPaid).toList();
    final totalRevenue = paidOrders.fold<double>(0, (s, o) => s + o.totalAmount);
    final alipayRev = paidOrders
        .where((o) => o.status == OrderStatus.paidAlipay)
        .fold<double>(0, (s, o) => s + o.totalAmount);
    final wechatRev = paidOrders
        .where((o) => o.status == OrderStatus.paidWechat)
        .fold<double>(0, (s, o) => s + o.totalAmount);
    final manualRev = paidOrders
        .where((o) => o.status == OrderStatus.paidManual)
        .fold<double>(0, (s, o) => s + o.totalAmount);
    final hasCost = _hasAnyCostData(paidOrders);
    final grossProfit = hasCost ? _computeGrossProfit(paidOrders) : 0.0;
    final top = _topProducts(paidOrders);

    return Scaffold(
      appBar: AppBar(
        title: Text('经营报表 · $kioskName'),
        actions: [
          IconButton(
            icon: const Icon(Icons.download_outlined),
            tooltip: '导出 CSV 对账单',
            onPressed: filtered.isEmpty ? null : () => _exportCsv(filtered),
          ),
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: _fetchHistory,
          ),
        ],
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(12),
              children: [
                if (_fromCacheOnly && _statusNotice != null)
                  Container(
                    margin: const EdgeInsets.only(bottom: 10),
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: Colors.amber.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(_statusNotice!, style: const TextStyle(fontSize: 12)),
                  ),

                // Time range filter
                Wrap(
                  spacing: 6,
                  children: [
                    ChoiceChip(
                      label: const Text('今日'),
                      selected: _timeRange == _TimeRange.today,
                      onSelected: (_) => setState(() => _timeRange = _TimeRange.today),
                    ),
                    ChoiceChip(
                      label: const Text('近 7 天'),
                      selected: _timeRange == _TimeRange.week,
                      onSelected: (_) => setState(() => _timeRange = _TimeRange.week),
                    ),
                    ChoiceChip(
                      label: const Text('本月'),
                      selected: _timeRange == _TimeRange.month,
                      onSelected: (_) => setState(() => _timeRange = _TimeRange.month),
                    ),
                    ChoiceChip(
                      label: const Text('全部'),
                      selected: _timeRange == _TimeRange.all,
                      onSelected: (_) => setState(() => _timeRange = _TimeRange.all),
                    ),
                  ],
                ),
                const SizedBox(height: 6),

                // Payment / status filter
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final entry in const [
                        (_OrderFilter.paidOnly, '仅已付款'),
                        (_OrderFilter.alipay, '支付宝'),
                        (_OrderFilter.wechat, '微信'),
                        (_OrderFilter.manual, '管理员确认'),
                        (_OrderFilter.all, '全部(含取消/超时)'),
                      ])
                        Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: FilterChip(
                            label: Text(entry.$2),
                            selected: _orderFilter == entry.$1,
                            onSelected: (_) => setState(() => _orderFilter = entry.$1),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),

                // Revenue & Profit Summary Card
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text('实收营业额', style: TextStyle(color: Colors.grey)),
                                Text(
                                  currencyFormat.format(totalRevenue),
                                  style: const TextStyle(
                                    fontSize: 28,
                                    fontWeight: FontWeight.bold,
                                    color: Colors.green,
                                  ),
                                ),
                              ],
                            ),
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                Text(
                                  '有效单数：${paidOrders.length} 笔',
                                  style: const TextStyle(fontWeight: FontWeight.w600),
                                ),
                                if (hasCost)
                                  Text(
                                    '预估毛利：${currencyFormat.format(grossProfit)}',
                                    style: const TextStyle(
                                      color: Colors.teal,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                              ],
                            ),
                          ],
                        ),
                        const Divider(height: 20),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text('支付宝 ${currencyFormat.format(alipayRev)}'),
                            Text('微信 ${currencyFormat.format(wechatRev)}'),
                            Text('手工 ${currencyFormat.format(manualRev)}'),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),

                // Top 10 Best-Sellers
                if (top.isNotEmpty)
                  Card(
                    child: ExpansionTile(
                      leading: const Icon(Icons.leaderboard_outlined),
                      title: Text('畅销商品排行 Top ${top.length}'),
                      children: [
                        for (var i = 0; i < top.length; i++)
                          ListTile(
                            dense: true,
                            leading: CircleAvatar(radius: 13, child: Text('${i + 1}')),
                            title: Text(top[i].name),
                            subtitle: Text('售出 ${top[i].qty} 件'),
                            trailing: Text(
                              currencyFormat.format(top[i].revenue),
                              style: const TextStyle(fontWeight: FontWeight.bold),
                            ),
                          ),
                      ],
                    ),
                  ),

                const SizedBox(height: 8),
                if (filtered.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(32),
                    child: Center(child: Text(l10n.noOrderHistory)),
                  )
                else
                  ...List.generate(filtered.length, (index) {
                    final order = filtered[index];
                    final date = DateTime.fromMillisecondsSinceEpoch(order.timestamp);
                    final shortId = order.id.length >= 4
                        ? order.id.substring(order.id.length - 4)
                        : order.id;
                    final statusColor = _statusColor(order);
                    return Card(
                      child: ExpansionTile(
                        leading: CircleAvatar(
                          backgroundColor: statusColor.withValues(alpha: 0.16),
                          child: Text(
                            '${index + 1}',
                            style: TextStyle(color: statusColor, fontWeight: FontWeight.bold),
                          ),
                        ),
                        title: Text(
                          l10n.orderNumber(shortId),
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                        subtitle: Text(
                          '${DateFormat('yyyy-MM-dd HH:mm').format(date)} · ${_statusLabel(order, l10n)}',
                        ),
                        trailing: Text(
                          currencyFormat.format(order.totalAmount),
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 16,
                            color: order.isPaid ? Colors.green : Colors.grey,
                          ),
                        ),
                        children: order.items.map((item) {
                          return ListTile(
                            title: Text(item.name),
                            subtitle: Text(l10n.quantityMultiplier(item.quantity)),
                            trailing: Text(currencyFormat.format(item.price * item.quantity)),
                            dense: true,
                          );
                        }).toList(),
                      ),
                    );
                  }),
              ],
            ),
    );
  }
}
