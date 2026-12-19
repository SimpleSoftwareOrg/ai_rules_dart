import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

/// Builds the HTTP request handler for the server.
Handler buildRouter() {
  final Router router = Router()
    ..get('/healthz', (Request _) => Response.ok('ok\n'))
    ..get(
      '/hello/<name>',
      (Request _, String name) => Response.ok('Hello, $name\n'),
    );
  return router.call;
}
