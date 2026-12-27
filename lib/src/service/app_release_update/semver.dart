/// Minimal semantic-versioning parser and comparator for release tags.
///
/// Follows semver 2.0.0 precedence: core numbers, then prerelease identifiers
/// (numeric < alphanumeric, a longer list wins over its own prefix), so
/// `2.0.0-pre.1 > 1.2.4` and `2.0.0 > 2.0.0-pre.1`. One deliberate deviation,
/// matching the app's own versioning: a numeric build number (`+12`) acts as
/// the final tie-breaker with a missing build counting as `0`, so rebuilt
/// releases of the same version are still ordered.
library;

class SemVer implements Comparable<SemVer> {
  const SemVer({
    required this.major,
    required this.minor,
    required this.patch,
    this.prerelease = const <String>[],
    this.buildNumber,
  });

  final int major;
  final int minor;
  final int patch;

  /// Dot-separated prerelease identifiers, e.g. `['pre', '1']`.
  final List<String> prerelease;

  /// Numeric part of the build metadata (`+12`); null when absent or
  /// non-numeric.
  final int? buildNumber;

  /// Parses `1.2.3`, `v1.2.3`, `1.2.3-pre.1` or `1.2.3-pre.1+12`. Null when
  /// the input is not a valid semver core version.
  static SemVer? tryParse(String input) {
    final RegExpMatch? match = RegExp(
      r'^v?(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z.-]+))?(?:\+(\d+))?$',
    ).firstMatch(input.trim());
    if (match == null) {
      return null;
    }
    return SemVer(
      major: int.parse(match.group(1)!),
      minor: int.parse(match.group(2)!),
      patch: int.parse(match.group(3)!),
      prerelease:
          match.group(4) == null
              ? const <String>[]
              : match.group(4)!.split('.'),
      buildNumber:
          match.group(5) == null ? null : int.tryParse(match.group(5)!),
    );
  }

  @override
  int compareTo(SemVer other) {
    final List<int> core = <int>[major, minor, patch];
    final List<int> otherCore = <int>[other.major, other.minor, other.patch];
    for (int i = 0; i < core.length; i++) {
      final int order = core[i].compareTo(otherCore[i]);
      if (order != 0) {
        return order;
      }
    }

    final int order = _comparePrerelease(other);
    if (order != 0) {
      return order;
    }
    return (buildNumber ?? 0).compareTo(other.buildNumber ?? 0);
  }

  int _comparePrerelease(SemVer other) {
    // A version without prerelease is newer than any of its prereleases.
    if (prerelease.isEmpty || other.prerelease.isEmpty) {
      return other.prerelease.length.compareTo(prerelease.length);
    }

    final int common =
        prerelease.length < other.prerelease.length
            ? prerelease.length
            : other.prerelease.length;
    for (int i = 0; i < common; i++) {
      final int order = _compareIdentifier(prerelease[i], other.prerelease[i]);
      if (order != 0) {
        return order;
      }
    }
    return prerelease.length.compareTo(other.prerelease.length);
  }

  /// Numeric identifiers compare numerically and always rank below
  /// alphanumeric ones (semver rule 11.4).
  static int _compareIdentifier(String a, String b) {
    final int? numberA = int.tryParse(a);
    final int? numberB = int.tryParse(b);
    if (numberA != null && numberB != null) {
      return numberA.compareTo(numberB);
    }
    if (numberA != null) {
      return -1;
    }
    if (numberB != null) {
      return 1;
    }
    return a.compareTo(b);
  }

  @override
  bool operator ==(Object other) => other is SemVer && compareTo(other) == 0;

  @override
  int get hashCode => Object.hash(major, minor, patch, prerelease, buildNumber);

  @override
  String toString() =>
      '$major.$minor.$patch${prerelease.isEmpty ? '' : '-${prerelease.join('.')}'}${buildNumber == null ? '' : '+$buildNumber'}';
}
