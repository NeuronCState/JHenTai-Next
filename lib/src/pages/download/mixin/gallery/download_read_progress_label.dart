import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../../service/read_progress_service.dart';

class DownloadReadProgressLabel extends StatelessWidget {
  const DownloadReadProgressLabel({
    super.key,
    required this.gid,
    required this.pageCount,
    required this.style,
  });

  final int gid;
  final int pageCount;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    return GetBuilder<ReadProgressService>(
      id: '${ReadProgressService.readProgressUpdateId}::$gid',
      builder:
          (_) => FutureBuilder<int?>(
            future: readProgressService.getSavedReadIndex(gid),
            builder: (_, snapshot) {
              if (snapshot.connectionState != ConnectionState.done ||
                  snapshot.hasError) {
                return const SizedBox.shrink();
              }
              final index = snapshot.data;
              final label =
                  index == null || index < 0
                      ? 'downloadReadFilter_unread'.tr
                      : '${(index + 1).clamp(0, pageCount)}/$pageCount';
              return Text(label, style: style);
            },
          ),
    );
  }
}
