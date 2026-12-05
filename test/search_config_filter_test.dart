import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/model/search_config.dart';

void main() {
  test(
    'excluded tags preserve the structured tag and use the minus operator',
    () {
      final tag = TagData(namespace: 'artist', key: 'an artist');
      final excluded = SearchConfig.withExcludedTag(tag, true);
      expect(
        SearchConfig.formatTag(excluded, withTranslation: false),
        '-artist:"an artist\$"',
      );
      expect(SearchConfig.withExcludedTag(excluded, false), tag);
      final manual = TagData(namespace: '', key: 'freeform');
      expect(SearchConfig.withExcludedTag(manual, true).key, '-freeform');
    },
  );

  test('temporary filter bypass leaves configured criteria intact', () {
    final config = SearchConfig(
      keyword: 'test',
      language: 'english',
      includeManga: false,
      minimumRating: 4,
      onlySearchExpungedGalleries: true,
    );
    final unfiltered = config.withoutFilters().toQueryParameters();
    expect(unfiltered['f_search'], 'test');
    expect(unfiltered['f_cats'], 0);
    expect(unfiltered['f_srdd'], isNull);
    expect(unfiltered['f_sh'], 'on');
    expect(unfiltered['f_sft'], 'on');
    expect(config.toQueryParameters()['f_srdd'], 4);
    expect(config.toQueryParameters()['f_cats'], 4);
  });
}
