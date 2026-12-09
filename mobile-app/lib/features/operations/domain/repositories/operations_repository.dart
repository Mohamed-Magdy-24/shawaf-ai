import '../entities/operations_snapshot.dart';

abstract class IOperationsRepository {
  /// The cameras of one site, read from the server.
  Future<OperationsSnapshot> getOperations(String siteId);
}
