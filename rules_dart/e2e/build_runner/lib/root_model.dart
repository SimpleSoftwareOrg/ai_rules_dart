import 'package:json_annotation/json_annotation.dart';

part 'root_model.g.dart';

@JsonSerializable()
class RootModel {
  RootModel({required this.id, required this.label});

  factory RootModel.fromJson(Map<String, dynamic> json) =>
      _$RootModelFromJson(json);

  final int id;
  final String label;

  Map<String, dynamic> toJson() => _$RootModelToJson(this);
}
