import 'package:http/http.dart' as http;

class MobileSession extends http.BaseClient {
  final inner = http.Client();
  String? session;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (session != null) request.headers['Cookie'] = session!;
    final response = await inner.send(request);
    final cookie = response.headers['set-cookie'];
    if (cookie != null) session = cookie.split(';').first;
    return response;
  }

  @override
  void close() => inner.close();
}

http.Client sessionClient() => MobileSession();
