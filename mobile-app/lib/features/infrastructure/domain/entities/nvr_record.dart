import 'package:equatable/equatable.dart';

/// One registered recorder as the backend reports it. The management page
/// used to read these fields out of the raw response maps; the coercions
/// below are the ones it applied, so the rendered rows cannot drift.
class NvrRecord extends Equatable {
  final String? id;
  final String? name;
  final String? vendor;
  final String? hostIp;

  const NvrRecord({this.id, this.name, this.vendor, this.hostIp});

  factory NvrRecord.fromJson(dynamic j) {
    if (j is! Map) return const NvrRecord();
    return NvrRecord(
      id: j['nvr_id']?.toString(),
      name: j['name']?.toString(),
      vendor: j['vendor']?.toString(),
      hostIp: j['host_ip']?.toString(),
    );
  }

  @override
  List<Object?> get props => [id, name, vendor, hostIp];
}
