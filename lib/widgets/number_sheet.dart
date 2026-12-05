import 'package:flutter/material.dart';

import '../number_words.dart';

/// 数字卡（M14）：点中数字 token / 搜索数字时展示，不走词典。
/// 内容全部由 number_words.dart 的确定性转换生成；**没有收藏按钮**
/// （数字不进生词本），也没有发音按钮——它就是一张对照表：
/// 阿拉伯数字本体 + 英文读法（基数/序数/年份/小数/百分数）。

/// 阅读页用：底部弹层（外壳与弹词框同款：透明底 + 24 圆角面板）。
Future<void> showNumberCardSheet(BuildContext context, String token) {
  final data = numberCardForToken(token);
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    barrierColor: Colors.black26,
    backgroundColor: Colors.transparent,
    builder: (ctx) => Container(
      decoration: BoxDecoration(
        color: Theme.of(ctx).colorScheme.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(22, 10, 22, 28),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 38,
                height: 4,
                decoration: BoxDecoration(
                  color: Theme.of(ctx).colorScheme.outlineVariant,
                  borderRadius: BorderRadius.circular(99),
                ),
              ),
            ),
            const SizedBox(height: 14),
            if (data != null)
              NumberCardView(data: data)
            else
              Text('「$token」超出数字卡支持的量级',
                  style: Theme.of(ctx).textTheme.bodyLarge),
          ],
        ),
      ),
    ),
  );
}

/// 首页搜索用：整页数字卡。
class NumberCardPage extends StatelessWidget {
  final NumberCardData data;

  const NumberCardPage({super.key, required this.data});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('数字卡')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(22, 18, 22, 28),
        child: NumberCardView(data: data),
      ),
    );
  }
}

/// 数字卡内容（弹层与整页共用）。
class NumberCardView extends StatelessWidget {
  final NumberCardData data;

  const NumberCardView({super.key, required this.data});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Flexible(
              child: Text(
                data.token,
                style: theme.textTheme.headlineMedium
                    ?.copyWith(fontWeight: FontWeight.w800),
              ),
            ),
            const SizedBox(width: 10),
            Container(
              padding:
                  const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: theme.colorScheme.primary.withOpacity(0.11),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                data.label,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.primary,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        _row(context, '读法', data.reading),
        if (data.cardinal != null) _row(context, '基数词', data.cardinal!),
        if (data.ordinal != null) _row(context, '序数词', data.ordinal!),
        if (data.yearReading != null)
          _row(context, '年份读法', data.yearReading!),
        const SizedBox(height: 10),
        Text(
          '数字卡由本地规则生成，不查词典、不能收藏。',
          style: theme.textTheme.bodySmall
              ?.copyWith(color: theme.colorScheme.outline, height: 1.5),
        ),
      ],
    );
  }

  Widget _row(BuildContext context, String label, String value) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 64,
            child: Text(
              label,
              style: theme.textTheme.bodyMedium
                  ?.copyWith(color: theme.colorScheme.outline),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: theme.textTheme.bodyLarge
                  ?.copyWith(fontWeight: FontWeight.w600, height: 1.4),
            ),
          ),
        ],
      ),
    );
  }
}
