// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'model.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

Item _$ItemFromJson(Map<String, dynamic> json) => Item(json['id'] as String)
  ..title = json['title'] as String
  ..size = (json['size'] as num).toInt();

Map<String, dynamic> _$ItemToJson(Item instance) => <String, dynamic>{
  'title': instance.title,
  'size': instance.size,
  'id': instance.id,
};

Map<String, dynamic> _$ReleaseToJson(Release instance) => <String, dynamic>{
  'name': instance.name,
  'order': instance.order,
  'done': instance.done,
};
