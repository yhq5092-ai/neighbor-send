/// Restrict fallback discovery to directly attached private IPv4 neighborhoods.
/// Multicast remains the primary path and works across larger LAN subnets.
bool isPrivateIPv4(String host) {
  final parts = host.split('.').map(int.tryParse).toList();
  if (parts.length != 4 || parts.any((n) => n == null || n < 0 || n > 255)) {
    return false;
  }
  return parts[0] == 10 ||
      (parts[0] == 172 && parts[1]! >= 16 && parts[1]! <= 31) ||
      (parts[0] == 192 && parts[1] == 168);
}

List<String> localPrefixes(List<String> addresses) => addresses
    .where(isPrivateIPv4)
    .map((host) => host.substring(0, host.lastIndexOf('.')))
    .toSet()
    .take(4)
    .toList();

List<String> localBroadcasts(List<String> addresses) =>
    localPrefixes(addresses).map((prefix) => '$prefix.255').toList();

List<String> localCandidates(List<String> addresses) => [
  for (final prefix in localPrefixes(addresses))
    for (var suffix = 1; suffix < 255; suffix++)
      if (!addresses.contains('$prefix.$suffix')) '$prefix.$suffix',
];
