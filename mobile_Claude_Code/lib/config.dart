class AppConfig {
  // Dirección del backend: la IP LAN de la Mac (ipconfig getifaddr en0).
  // Es el ÚNICO lugar con la IP: los JSON del backend traen rutas relativas
  // (/static/..., /api/...) y la app les antepone esta dirección.
  //
  // Para usar otra IP sin editar este archivo:
  //   flutter run -d <id> --dart-define=API_BASE_URL=http://192.168.2.9:8080
  static const String baseUrl = String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: 'http://192.168.2.5:8080',
  );

  /// Convierte una ruta relativa del backend ("/static/images/1.jpg") en una
  /// URL completa con [baseUrl]. Una URL que ya es completa queda igual.
  static String resolve(String url) =>
      url.isEmpty ? url : Uri.parse(baseUrl).resolve(url).toString();
}
