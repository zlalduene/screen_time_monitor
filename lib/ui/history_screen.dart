import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../data/monitor_api.dart';
import '../theme.dart';

/// 完整的亮屏 / 息屏记录列表。
///
/// 按天分组、不截断条数，每条右侧显示「这一次状态持续了多久」，
/// 息屏那条的时长就是这段睡了 / 闲置了多久。
class HistoryScreen extends StatefulWidget {
  const HistoryScreen({super.key});

  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<HistoryScreen> {
  List<ScreenEventItem>? _items;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final items = await MonitorApi.history();
      if (!mounted) return;
      setState(() {
        _items = items;
        _error = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _items = const [];
        _error = error;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
        systemNavigationBarColor: palette.bg,
        systemNavigationBarIconBrightness:
            isDark ? Brightness.light : Brightness.dark,
      ),
      child: Scaffold(
        appBar: AppBar(
          backgroundColor: palette.bg,
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          titleSpacing: 4,
          title: Text(
            '亮屏 / 息屏记录',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.2,
              color: palette.ink,
            ),
          ),
          iconTheme: IconThemeData(color: palette.ink),
        ),
        body: _buildBody(palette),
      ),
    );
  }

  Widget _buildBody(AppPalette palette) {
    final items = _items;
    if (items == null) {
      return Center(
        child: SizedBox(
          width: 22,
          height: 22,
          child: CircularProgressIndicator(strokeWidth: 2, color: palette.accent),
        ),
      );
    }

    if (items.isEmpty) {
      return Center(
        child: Text(
          _error == null ? '暂无亮屏 / 息屏记录' : '读取记录失败：$_error',
          style: TextStyle(fontSize: 12.5, color: palette.inkMuted),
        ),
      );
    }

    final groups = _groupByDay(items, palette);

    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 32),
      itemCount: groups.length + 2,
      itemBuilder: (context, index) {
        if (index == 0) return _buildSummary(palette, items);
        if (index == groups.length + 1) {
          return Padding(
            padding: const EdgeInsets.only(top: 18),
            child: Center(
              child: Text(
                '最多保留最近 30 天，开关次数再多也不会挤掉旧记录',
                style: TextStyle(fontSize: 11, color: palette.inkMuted),
              ),
            ),
          );
        }
        return groups[index - 1];
      },
    );
  }

  Widget _buildSummary(AppPalette palette, List<ScreenEventItem> items) {
    final now = DateTime.now();
    final since = now.subtract(const Duration(hours: 24));

    Duration? longestOff;
    for (final item in items) {
      if (item.on || item.at.isBefore(since)) continue;
      if (longestOff == null || item.duration > longestOff) {
        longestOff = item.duration;
      }
    }

    final latest = items.first;

    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Container(
        padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
        decoration: BoxDecoration(
          color: palette.surface,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: palette.line),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _SummaryRow(
              palette: palette,
              label: '最近 24 小时最长息屏',
              value:
                  longestOff == null ? '—' : _formatDuration(longestOff),
              strong: true,
            ),
            const SizedBox(height: 12),
            _SummaryRow(
              palette: palette,
              label: latest.on ? '最近一次亮屏' : '最近一次息屏',
              value: latest.ongoing
                  ? '${_formatDuration(latest.duration)}（进行中）'
                  : _formatDuration(latest.duration),
            ),
          ],
        ),
      ),
    );
  }

  /// 每天的记录单独成一张卡片，卡片头部是当天的统计。
  List<Widget> _groupByDay(
    List<ScreenEventItem> items,
    AppPalette palette,
  ) {
    final groups = <String, List<ScreenEventItem>>{};
    for (final item in items) {
      final key = '${item.at.year}-${item.at.month}-${item.at.day}';
      groups.putIfAbsent(key, () => []).add(item);
    }

    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final result = <Widget>[];

    for (final entry in groups.entries) {
      final dayItems = entry.value;
      final day = DateTime(
        dayItems.first.at.year,
        dayItems.first.at.month,
        dayItems.first.at.day,
      );
      var onCount = 0;
      var onTotal = Duration.zero;
      for (final item in dayItems) {
        if (!item.on) continue;
        onCount++;
        onTotal += item.duration;
      }

      final diff = today.difference(day).inDays;
      final title = diff == 0
          ? '今天'
          : diff == 1
              ? '昨天'
              : '${day.month}月${day.day}日 · 周${_weekday(day)}';

      result.add(
        Padding(
          padding: EdgeInsets.only(top: result.isEmpty ? 0 : 22, bottom: 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.2,
                  color: palette.ink,
                ),
              ),
              const Spacer(),
              Text(
                '亮屏 $onCount 次 · ${_formatDuration(onTotal)}',
                style: TextStyle(
                  fontSize: 11,
                  color: palette.inkMuted,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        ),
      );

      result.add(
        Container(
          decoration: BoxDecoration(
            color: palette.surface,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: palette.line),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          child: Column(
            children: [
              for (var i = 0; i < dayItems.length; i++) ...[
                if (i > 0) Divider(height: 1, color: palette.line),
                ScreenEventRow(item: dayItems[i], palette: palette),
              ],
            ],
          ),
        ),
      );
    }
    return result;
  }
}

/// 单条亮屏 / 息屏记录：时间、状态、该状态持续时长。
class ScreenEventRow extends StatelessWidget {
  final ScreenEventItem item;
  final AppPalette palette;

  const ScreenEventRow({super.key, required this.item, required this.palette});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Row(
        children: [
          Text(
            _formatTime(item.at),
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: palette.ink,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(width: 14),
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: item.on ? palette.accent : palette.inkMuted,
            ),
          ),
          const SizedBox(width: 8),
          Text(
            item.on ? '亮屏' : '息屏',
            style: TextStyle(fontSize: 12.5, color: palette.inkMuted),
          ),
          const Spacer(),
          Text(
            item.ongoing
                ? '${_formatDuration(item.duration)} · 至今'
                : _formatDuration(item.duration),
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: item.on ? palette.inkMuted : palette.ink,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

class _SummaryRow extends StatelessWidget {
  final AppPalette palette;
  final String label;
  final String value;
  final bool strong;

  const _SummaryRow({
    required this.palette,
    required this.label,
    required this.value,
    this.strong = false,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Text(label, style: TextStyle(fontSize: 12, color: palette.inkMuted)),
        const Spacer(),
        Text(
          value,
          style: TextStyle(
            fontSize: strong ? 16 : 13,
            fontWeight: FontWeight.w600,
            color: palette.ink,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }
}

String _weekday(DateTime time) {
  const weekdays = ['一', '二', '三', '四', '五', '六', '日'];
  return weekdays[time.weekday - 1];
}

String _formatTime(DateTime time) {
  String two(int value) => value.toString().padLeft(2, '0');
  return '${two(time.hour)}:${two(time.minute)}';
}

String _formatDuration(Duration duration) {
  final total = duration.inSeconds;
  if (total < 60) return '$total 秒';
  if (total < 3600) return '${duration.inMinutes} 分钟';
  final hours = duration.inHours;
  final minutes = duration.inMinutes % 60;
  if (minutes == 0) return '$hours 小时';
  return '$hours 小时 $minutes 分';
}
