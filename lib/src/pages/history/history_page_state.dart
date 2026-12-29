import '../../routes/routes.dart';
import '../base/old_base_page_state.dart';

class HistoryPageState extends OldBasePageState {
  @override
  String get route => Routes.history;

  bool isTimelineMode = true;
  final Map<int, DateTime> lastReadTimes = {};
  final List<DateTime> galleryReadTimes = [];
  final List<String> galleryReadDates = [];
}
