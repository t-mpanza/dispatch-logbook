  static Future<UpdateInfo> checkForUpdates({
    http.Client? client,
    String? currentVersion,
  }) async {
    final currentVer =
        currentVersion ?? await getCurrentVersion();
