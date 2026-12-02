# WorkManager's Room database is created by reflection; R8 stripped it in 0.11.0 and the app crashed at launch.
-keep class androidx.work.** { *; }
-keep class androidx.room.** { *; }
-keep class * extends androidx.room.RoomDatabase { *; }
-keep class **_Impl { *; }
-dontwarn androidx.work.**

# 0.15.0 label reading + product cut-out (LabelChannel.kt): ML Kit text recognition (bundled
# Latin) and subject segmentation (Play services). Both AARs ship consumer R8 rules; on top,
# ML Kit finds its component registrars BY CLASS NAME from manifest meta-data
# (MlKitComponentDiscoveryService -> com.google.mlkit.*.internal.*Registrar) and the bundled
# text model is native code reached over JNI, so keep those explicitly (a stripped registrar
# only shows at runtime, which no test can catch).
-keep class com.google.mlkit.** { *; }
-keep class com.google.android.gms.internal.mlkit_vision_text_bundled_common.** { *; }
-keep class com.google.android.gms.internal.mlkit_vision_subject_segmentation.** { *; }
# The bundled model's Java side called from its native code, and the dynamite module
# descriptors that Play services looks up by class name (checked in the AARs: packages
# com/google/android/libraries/vision/visionkit/** and gms/dynamite/descriptors/**).
-keep class com.google.android.libraries.vision.visionkit.** { *; }
-keep class com.google.android.gms.dynamite.descriptors.** { *; }
-keepclasseswithmembernames class * { native <methods>; }
-dontwarn com.google.mlkit.**
-dontwarn com.google.android.gms.internal.mlkit_vision_**

# 0.17.0 automatic updates (UpdateChannel.kt): WorkManager creates UpdateWorker by class name
# (androidx.work's consumer rules keep ListenableWorker subclasses' constructors; this is
# belt and braces), the manifest names UpdateResultReceiver. No other reflection.
-keep class com.gymbuddy.gymbuddy.UpdateWorker { public <init>(android.content.Context, androidx.work.WorkerParameters); }
-keep class com.gymbuddy.gymbuddy.UpdateResultReceiver { public <init>(); }

# 0.13.0 encrypted backup (VaultKeys.kt / VaultChannel): plain JCA + AndroidKeyStore calls,
# MethodChannel by name, no reflection, no annotations -> no keep rule needed. The release
# build is launched on a device to prove it (BUILD_RULES 7.3).
