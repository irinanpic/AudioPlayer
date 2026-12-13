# audio_service / just_audio の動的リソース参照およびサービス連携クラスを R8 から保護
-keep class com.ryanheise.audioservice.** { *; }
-keep class com.ryanheise.just_audio.** { *; }
-keepclassmembers class **.R$drawable {
    public static int ic_stat_music_note;
    public static int audio_service_*;
}
