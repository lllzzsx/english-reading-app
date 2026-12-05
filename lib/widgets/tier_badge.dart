import 'package:flutter/material.dart';

/// 「考研」小徽标（M11）：tier='ky' 的词在弹词框与单词详情页标题旁显示，
/// 陶土色（主题 primary）淡底胶囊，与详情页「AI 生成」徽标同一视觉语言。
/// 非考研词（ext）不显示任何标签；专名（prop）用 [PropKindLabel]。
class TierBadge extends StatelessWidget {
  const TierBadge({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: theme.colorScheme.primary.withOpacity(0.13),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        '考研',
        style: theme.textTheme.labelSmall?.copyWith(
          color: theme.colorScheme.primary,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

/// 专名 kind 小字标注（M11）：人名 / 地名 / 专名，低调描边胶囊，
/// 只说明「这是个专名、大概是哪类」，不抢正文释义的版面。
class PropKindLabel extends StatelessWidget {
  final String kind;
  const PropKindLabel({super.key, required this.kind});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        border: Border.all(color: theme.colorScheme.outlineVariant),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        kind,
        style: theme.textTheme.labelSmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}
