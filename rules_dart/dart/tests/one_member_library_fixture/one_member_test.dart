import 'package:one_member/member.dart';
import 'package:one_member_over/over.dart';

void main() {
  final said = '${fromMember()}, ${over()}';
  if (said != 'member, over member') throw StateError(said);
}
