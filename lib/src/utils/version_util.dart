/// Compares release versions such as `v8.0.18` and `v8.0.18+345`.
int compareVersion(String a, String b) {
  final List<String> versionA = a.split('+');
  final List<String> versionB = b.split('+');
  final List<String> numberA = versionA.first
      .replaceFirst(RegExp(r'^v'), '')
      .split('.');
  final List<String> numberB = versionB.first
      .replaceFirst(RegExp(r'^v'), '')
      .split('.');

  if (numberA.length != numberB.length) {
    return 0;
  }

  for (int i = 0; i < numberA.length; i++) {
    final int? partA = int.tryParse(numberA[i]);
    final int? partB = int.tryParse(numberB[i]);
    if (partA == null || partB == null) {
      return 0;
    }
    if (partA != partB) {
      return partA.compareTo(partB);
    }
  }

  final int buildA =
      versionA.length == 2 ? int.tryParse(versionA.last) ?? 0 : 0;
  final int buildB =
      versionB.length == 2 ? int.tryParse(versionB.last) ?? 0 : 0;
  return buildA.compareTo(buildB);
}
