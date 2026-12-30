import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:crypto/crypto.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:sign_in_with_apple/sign_in_with_apple.dart';

import '../models/user_profile.dart';
import 'account_ledger.dart';
import 'household_service.dart';
import 'sync_service.dart';

/// Authentication service wrapping Firebase Auth
class AuthService {
  factory AuthService() => _instance;
  AuthService._internal();
  static final AuthService _instance = AuthService._internal();

  final FirebaseAuth _auth = FirebaseAuth.instance;
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  // Explicit scope: constructing GoogleSignIn() bare can make token minting
  // on silently-restored sessions fail with MISSING_SCOPE (seen during
  // account-deletion reauth on device).
  final GoogleSignIn _googleSignIn = GoogleSignIn(scopes: ['email']);

  /// Current Firebase user
  User? get currentUser => _auth.currentUser;

  /// Auth state changes stream
  Stream<User?> get authStateChanges => _auth.authStateChanges();

  /// Sign in with Google
  Future<UserCredential> signInWithGoogle() async {
    final googleUser = await _googleSignIn.signIn();
    if (googleUser == null) {
      throw FirebaseAuthException(
        code: 'sign-in-cancelled',
        message: 'Google sign-in was cancelled',
      );
    }

    final googleAuth = await googleUser.authentication;
    final credential = GoogleAuthProvider.credential(
      accessToken: googleAuth.accessToken,
      idToken: googleAuth.idToken,
    );

    final userCredential = await _auth.signInWithCredential(credential);
    await _profileAfterSignIn(userCredential.user!);
    return userCredential;
  }

  /// Sign in with email and password
  Future<UserCredential> signInWithEmail(String email, String password) async {
    final userCredential = await _auth.signInWithEmailAndPassword(
      email: email,
      password: password,
    );
    await _profileAfterSignIn(userCredential.user!);
    return userCredential;
  }

  /// Sign up with email and password
  Future<UserCredential> signUpWithEmail(
    String email,
    String password,
    String displayName,
  ) async {
    final userCredential = await _auth.createUserWithEmailAndPassword(
      email: email,
      password: password,
    );
    // The account exists and the user is signed in from here on: a dropped
    // network must not show "sign-up failed".
    await _profileAfterSignIn(userCredential.user!, displayName: displayName);
    return userCredential;
  }

  /// Sign in with Apple
  Future<UserCredential> signInWithApple() async {
    final rawNonce = _generateNonce();
    final nonce = _sha256ofString(rawNonce);

    final appleCredential = await SignInWithApple.getAppleIDCredential(
      scopes: [
        AppleIDAuthorizationScopes.email,
        AppleIDAuthorizationScopes.fullName,
      ],
      nonce: nonce,
    );

    final oauthCredential = OAuthProvider('apple.com').credential(
      idToken: appleCredential.identityToken,
      rawNonce: rawNonce,
    );

    final userCredential = await _auth.signInWithCredential(oauthCredential);

    // Apple may provide name only on first sign-in
    final name = [
      appleCredential.givenName,
      appleCredential.familyName,
    ].where((n) => n != null).join(' ');

    await _profileAfterSignIn(userCredential.user!, displayName: name);
    return userCredential;
  }

  /// Sign out
  Future<void> signOut() async {
    // Tear down Firestore listeners BEFORE invalidating auth. Cancelling
    // snapshot subscriptions while the token is still valid prevents the
    // `permission-denied` noise that would otherwise fire the moment the
    // user is signed out and the listener attempts one more read under a
    // null/other auth context.
    final uid = _auth.currentUser?.uid;
    SyncService().dispose();
    // Only drops the cached Google session: a failure there (no Play
    // services, no network) must not keep the user signed in.
    try {
      await _googleSignIn.signOut();
    } catch (e) {
      debugPrint('Google sign-out failed: $e');
    }
    try {
      await _auth.signOut();
    } catch (_) {
      if (uid != null) unawaited(SyncService().initialize(uid));
      rethrow;
    }
  }

  /// Delete account and clean up Firestore data.
  ///
  /// Order matters, twice over:
  /// 1. Re-authenticate FIRST — `user.delete()` demands a recent login,
  ///    and discovering that after the wipe would leave a data-less
  ///    account behind. A stale session aborts here with nothing deleted.
  /// 2. Household teardown goes through HouseholdService: its member-first
  ///    ordering is required by the `isHouseholdMember` Firestore rule
  ///    (which reads the household doc — so that doc must be deleted
  ///    LAST), and it also cleans split proposals and reference subs.
  ///
  /// The data on this device stays, as data without an account.
  Future<void> deleteAccount() async {
    final user = _auth.currentUser;
    if (user == null) return;

    final uid = user.uid;

    await _ensureRecentLogin(user);

    // Stop syncing first: the listener would answer every delete below by
    // deleting the local copy. And forget what was synced, or a deletion
    // that fails halfway would do the same at the next start.
    final sync = SyncService()..dispose();
    await AccountLedger().forgetSynced(uid);
    try {
      await _deleteCloudAccount(user);
    } catch (_) {
      unawaited(sync.initialize(uid));
      rethrow;
    }
    await sync.releaseLocalData(uid);

    // Drop the cached Google session so a later "sign in" can't silently
    // hand back credentials for the account we just deleted.
    try {
      await _googleSignIn.signOut();
    } catch (e) {
      debugPrint('Google sign-out after account deletion failed: $e');
    }
  }

  Future<void> _deleteCloudAccount(User user) async {
    final uid = user.uid;

    // The newest version of everything, while the cloud is untouched.
    await SyncService().importCloudData(uid);

    // Leave/disband household. A failed partner-profile update must not
    // strand the deletion: the partner's device self-heals via
    // householdCleanupProvider once the household doc disappears. Without a
    // connection, though, stop here: nothing has been deleted yet.
    try {
      final userDoc = await _firestore.collection('users').doc(uid).get();
      final householdId = userDoc.data()?['householdId'] as String?;
      if (householdId != null) {
        final householdDoc =
            await _firestore.collection('households').doc(householdId).get();
        if (!householdDoc.exists) {
          // Dangling reference — just clear it on our own profile.
          await _firestore.collection('users').doc(uid).update({
            'householdId': FieldValue.delete(),
          });
        } else if (householdDoc.data()?['createdBy'] == uid) {
          await HouseholdService().disbandHousehold(uid);
        } else {
          await HouseholdService().leaveHousehold(uid);
        }
      }
    } on TimeoutException {
      rethrow;
    } catch (e) {
      if (e is FirebaseException && e.code == 'unavailable') rethrow;
      debugPrint('Household teardown during account deletion failed: $e');
    }

    // Subcollections don't go with the profile document.
    await SyncService().deleteCloudData(uid, forGood: true);

    // Delete user profile document
    await _firestore.collection('users').doc(uid).delete();

    // Delete Firebase Auth account
    await user.delete();
  }

  /// Firebase rejects `user.delete()` when the last sign-in is older than
  /// its recent-login window (~5 minutes). Verify/refresh credentials
  /// BEFORE any data is wiped, so a stale session aborts cleanly.
  ///
  /// Google users are re-authenticated in place (silently when possible).
  /// Email/Apple users get a `requires-recent-login` error the UI can
  /// translate into "sign in again, then retry".
  Future<void> _ensureRecentLogin(User user) async {
    final lastSignIn = user.metadata.lastSignInTime;
    if (lastSignIn != null &&
        DateTime.now().difference(lastSignIn) < const Duration(minutes: 5)) {
      return;
    }

    final providers = user.providerData.map((p) => p.providerId).toSet();
    if (providers.contains('google.com')) {
      try {
        await _reauthenticateWithGoogle(user);
        return;
      } catch (e) {
        // Any reauth failure (cancelled picker, MISSING_SCOPE token errors,
        // user-mismatch) falls through to the clean abort below — nothing
        // has been deleted at this point.
        debugPrint('Google reauth for account deletion failed: $e');
      }
    }

    throw FirebaseAuthException(
      code: 'requires-recent-login',
      message:
          'For security, sign out and sign back in, then retry deleting '
          'your account.',
    );
  }

  Future<void> _reauthenticateWithGoogle(User user) async {
    var googleUser = await _googleSignIn.signInSilently();
    googleUser ??= await _googleSignIn.signIn();
    if (googleUser == null) {
      throw Exception('Google sign-in cancelled');
    }

    GoogleSignInAuthentication googleAuth;
    try {
      googleAuth = await googleUser.authentication;
    } on Exception {
      // Silently-restored sessions can fail token minting (MISSING_SCOPE).
      // Drop the session and get a fresh interactive one — new consent,
      // new tokens.
      await _googleSignIn.signOut();
      googleUser = await _googleSignIn.signIn();
      if (googleUser == null) {
        throw Exception('Google sign-in cancelled');
      }
      googleAuth = await googleUser.authentication;
    }

    // Throws user-mismatch if a different Google account was picked —
    // which correctly aborts before anything is deleted.
    await user.reauthenticateWithCredential(
      GoogleAuthProvider.credential(
        accessToken: googleAuth.accessToken,
        idToken: googleAuth.idToken,
      ),
    );
  }

  /// Send password reset email
  Future<void> resetPassword(String email) async {
    await _auth.sendPasswordResetEmail(email: email);
  }

  /// Get user profile from Firestore
  Future<UserProfile?> getUserProfile(String uid) async {
    final doc = await _firestore.collection('users').doc(uid).get();
    if (!doc.exists) return null;
    return UserProfile.fromJson({...doc.data()!, 'uid': uid});
  }

  /// Stream user profile changes
  Stream<UserProfile?> userProfileStream(String uid) {
    return _firestore.collection('users').doc(uid).snapshots().map((doc) {
      if (!doc.exists) return null;
      return UserProfile.fromJson({...doc.data()!, 'uid': uid});
    });
  }

  /// Update user profile in Firestore
  Future<void> updateUserProfile(UserProfile profile) async {
    await _firestore
        .collection('users')
        .doc(profile.uid)
        .set(profile.toJson(), SetOptions(merge: true));
  }

  /// Change the signed-in user's name. Needs a connection; the household
  /// picks the new name up from the profile.
  Future<void> updateDisplayName(String name) async {
    final user = _auth.currentUser;
    if (user == null) throw StateError('Not signed in');
    const limit = Duration(seconds: 10);
    await user.updateDisplayName(name).timeout(limit);
    // One from sign-up that is still waiting is outdated now, and so may be the
    // profile.
    await AccountLedger().setPendingName(user.uid, null);
    await ensureProfile(user);
    await _firestore.collection('users').doc(user.uid).update({
      'displayName': name,
      'updatedAt': DateTime.now().toIso8601String(),
    }).timeout(limit);
  }

  /// What is left to do after a successful sign-in: note [displayName], if a
  /// new one was given, and see to the profile. Never throws and doesn't wait
  /// for a lost connection: the user IS signed in, and [ensureProfile] (run on
  /// every auth change) makes up for what is missing.
  Future<void> _profileAfterSignIn(User user, {String displayName = ''}) async {
    // Kept on the device, for [ensureProfile]: given once, it would be lost if
    // the app was closed before it is saved.
    final done = await attemptAll([
      if (displayName.isNotEmpty)
        () => AccountLedger().setPendingName(user.uid, displayName),
      if (displayName.isNotEmpty) () => user.updateDisplayName(displayName),
      () => _ensureUserProfile(user, displayName: displayName),
    ]);
    if (done) {
      await attemptAll([() => AccountLedger().setPendingName(user.uid, null)]);
    }
  }

  /// Make sure users/{uid} exists for [user]. Idempotent; called on every
  /// auth change and before household writes that `update()` the profile.
  /// Throws when the server can't be reached (callers retry).
  Future<void> ensureProfile(User user) async {
    final displayName = AccountLedger().pendingName(user.uid);
    if (displayName != null && (user.displayName ?? '').isEmpty) {
      try {
        await user.updateDisplayName(displayName).timeout(_limit);
      } catch (e) {
        debugPrint('Retrying display name failed: $e');
      }
    }
    await ensureUserProfileDoc(
      _firestore,
      uid: user.uid,
      displayName: displayName ?? user.displayName ?? '',
      email: user.email ?? '',
      photoUrl: user.photoURL,
    );
    if (displayName != null) {
      await AccountLedger().setPendingName(user.uid, null);
    }
  }

  /// [ensureProfile] for the signed-in user with [uid]; no-op otherwise.
  Future<void> ensureProfileFor(String uid) async {
    final user = _auth.currentUser;
    if (user == null || user.uid != uid) return;
    await ensureProfile(user);
  }

  /// [ensureProfile] with backoff, for the auth-state listener: a sign-up
  /// that lost the network gets its profile once the connection is back.
  Future<void> ensureProfileWithRetry(User user) async {
    const delays = [5, 15, 45, 120, 300];
    for (var attempt = 0; ; attempt++) {
      try {
        await ensureProfile(user);
        return;
      } catch (e) {
        if (attempt >= delays.length || _auth.currentUser?.uid != user.uid) {
          debugPrint('Profile still missing, giving up until next start: $e');
          return;
        }
        await Future<void>.delayed(Duration(seconds: delays[attempt]));
        if (_auth.currentUser?.uid != user.uid) return;
      }
    }
  }

  /// Ensure user profile exists in Firestore after sign-in
  Future<void> _ensureUserProfile(User user, {String displayName = ''}) async {
    final created = await ensureUserProfileDoc(
      _firestore,
      uid: user.uid,
      displayName: displayName.isEmpty ? user.displayName ?? '' : displayName,
      email: user.email ?? '',
      photoUrl: user.photoURL,
    );
    if (created) return;
    // Update last sign-in info
    await _firestore.collection('users').doc(user.uid).update({
      'updatedAt': DateTime.now().toIso8601String(),
      if (user.photoURL != null) 'photoUrl': user.photoURL,
    }).timeout(_limit);
  }

  /// Generate a random nonce for Apple Sign In
  String _generateNonce([int length = 32]) {
    const charset =
        '0123456789ABCDEFGHIJKLMNOPQRSTUVXYZabcdefghijklmnopqrstuvwxyz-._';
    final random = Random.secure();
    return List.generate(length, (_) => charset[random.nextInt(charset.length)])
        .join();
  }

  /// SHA256 hash for Apple Sign In nonce
  String _sha256ofString(String input) {
    final bytes = utf8.encode(input);
    final digest = sha256.convert(bytes);
    return digest.toString();
  }
}

/// How long to wait for an answer before treating the connection as lost.
const Duration _limit = Duration(seconds: 10);

/// Runs [steps] one after the other, for [limit] at most. None of them can
/// fail the caller: one that throws doesn't keep the next from running, and
/// what hangs on a lost connection goes on in the background. Whether all of
/// it is done.
@visibleForTesting
Future<bool> attemptAll(
  List<Future<void> Function()> steps, {
  Duration limit = _limit,
}) async {
  var done = true;
  Future<void> run() async {
    for (final step in steps) {
      try {
        await step();
      } catch (e) {
        debugPrint('After sign-in, will be tried again: $e');
        done = false;
      }
    }
  }

  await run().timeout(
    limit,
    onTimeout: () {
      debugPrint('After sign-in: no answer, will be tried again');
      done = false;
    },
  );
  return done;
}

/// Create users/{uid} if it doesn't exist. Leave an existing one alone, except
/// to give it a name if it has none: it can have been created at sign-up
/// before the name was known. Whether it was created.
///
/// Reads from the server, never the local cache: an offline cache that
/// hasn't seen the doc would report "missing", and recreating it would
/// wipe the user's householdId. Offline → throws, nothing written.
/// The create is a merge that never sets householdId, so even a race with
/// a household write can't clear it.
Future<bool> ensureUserProfileDoc(
  FirebaseFirestore firestore, {
  required String uid,
  required String displayName,
  required String email,
  String? photoUrl,
  DateTime? now,
}) async {
  final ref = firestore.collection('users').doc(uid);
  final doc =
      await ref.get(const GetOptions(source: Source.server)).timeout(_limit);
  if (doc.exists) {
    final name = doc.data()?['displayName'] as String? ?? '';
    if (name.trim().isEmpty && displayName.isNotEmpty) {
      await ref.update({'displayName': displayName}).timeout(_limit);
    }
    return false;
  }
  final at = (now ?? DateTime.now()).toIso8601String();
  await ref.set({
    'uid': uid,
    // An empty one could replace the name another call has just written.
    if (displayName.isNotEmpty) 'displayName': displayName,
    'email': email,
    'photoUrl': photoUrl,
    'isPro': false,
    'createdAt': at,
    'updatedAt': at,
  }, SetOptions(merge: true),).timeout(_limit);
  return true;
}
