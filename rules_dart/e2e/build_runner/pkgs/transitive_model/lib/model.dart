import 'package:json_annotation/json_annotation.dart';
import 'package:transitive_mid/mid.dart';

part 'model.g.dart';

@JsonSerializable()
class Item extends Base {
  Item(this.id);

  factory Item.fromJson(Map<String, dynamic> json) => _$ItemFromJson(json);

  final String id;

  Map<String, dynamic> toJson() => _$ItemToJson(this);
}

@JsonSerializable(createFactory: false)
class Release extends Stage {
  Release(super.name);

  bool done = false;

  Map<String, dynamic> toJson() => _$ReleaseToJson(this);
}
