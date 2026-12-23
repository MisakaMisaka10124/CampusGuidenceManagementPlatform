import 'package:http/http.dart' as http;

http.Client sessionClient() => http.Client();

String defaultPlatformApiOrigin(String env) => Uri.base.origin;
