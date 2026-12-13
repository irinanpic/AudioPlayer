# audio_service / just_audio の動的リソース参照およびサービス連携クラスを R8 から保護
-keep class com.ryanheise.audioservice.** { *; }
-keep class com.ryanheise.just_audio.** { *; }
-keepclassmembers class **.R$drawable {
    public static int ic_stat_music_note;
    public static int audio_service_*;
    public static int widget_background_*;
    public static int widget_button_ripple;
    public static int ic_widget_*;
}
-keepclassmembers class **.R$layout {
    public static int step_tune_widget;
    public static int widget_character_frame;
}
-keepclassmembers class **.R$xml {
    public static int step_tune_widget_info;
}

# ホーム画面ウィジェットおよび MethodChannel ブリッジ関連クラスを R8 難読化・削除から保護
-keep class com.simpleaudio.simple_audio_player.MainActivity { *; }
-keep class com.simpleaudio.simple_audio_player.StepTuneWidgetProvider { *; }
-keep class com.simpleaudio.simple_audio_player.StepTuneWidgetProvider$* { *; }
-keep class com.simpleaudio.simple_audio_player.WidgetBridgeManager { *; }
-keep class com.simpleaudio.simple_audio_player.WidgetBridgeManager$* { *; }
-keep class com.simpleaudio.simple_audio_player.WidgetStateStore { *; }
-keep class com.simpleaudio.simple_audio_player.WidgetState { *; }
