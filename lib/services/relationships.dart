/// Who the signed-in user is and who their friends are — kept in memory so
/// profile data can be filtered the moment it is read (e.g. a profile photo
/// set to "only friends" is simply not there for anyone else).
class Relationships {
  Relationships._();

  static String myUid = '';
  static Set<String> friends = {};

  static bool isFriendOrMe(String uid) => uid == myUid || friends.contains(uid);

  static void reset() {
    myUid = '';
    friends = {};
  }
}
