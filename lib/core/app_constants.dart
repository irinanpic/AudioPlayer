/// アプリケーション全体で共有する定数・設定値定義。
///
/// ロジックから定数・設定値を分離する設計原則に基づき、
/// 対応拡張子、DB設定、UIブレークポイント、キャラクター既定値等を集約する。
abstract final class AppConstants {
  /// アプリケーション表示名
  static const String appTitle = 'StepTune';

  /// SQLiteデータベースファイル名
  static const String databaseFileName = 'simple_audio_player.db';

  /// SQLiteスキーマバージョン（v2: tracks.bitrate_kbps 追加）
  static const int databaseVersion = 2;

  /// スキャン対象の音声ファイル拡張子一覧（小文字ドット付き）
  static const Set<String> supportedAudioExtensions = {
    '.mp3',
    '.flac',
    '.m4a',
    '.wav',
    '.ogg',
  };

  /// 同梱キャラクターアセットのディレクトリ一覧
  static const List<String> bundledCharacterPaths = [
    'assets/characters/horn_girl',
    'assets/characters/pixel_runner',
  ];

  /// 初期選択されるキャラクターID
  static const String defaultCharacterId = 'horn_girl';

  /// キャラクターの既定FPS
  static const int defaultCharacterFps = 10;

  /// キャラクターの既定表示サイズ（論理ピクセル）
  static const double defaultCharacterSize = 72.0;

  /// キャラクターの最小表示サイズ（論理ピクセル）
  static const double minCharacterSize = 48.0;

  /// キャラクターの最大表示サイズ（論理ピクセル）
  static const double maxCharacterSize = 108.0;

  /// 埋め込みアートワーク未設定時に親フォルダから探索するカバー画像ファイル名一覧
  static const List<String> coverImageFileNames = [
    'cover.jpg',
    'cover.png',
    'folder.jpg',
    'folder.png',
    'front.jpg',
    'front.png',
    'album.jpg',
    'album.png',
  ];

  /// 1ペイン／2ペイン表示を切り替える横幅ブレークポイント（論理ピクセル）
  static const double twoPaneBreakpointWidth = 840.0;

  /// シークバーの高速ドラッグ判定しきい値（ピクセル/秒）
  static const double seekFastVelocityThreshold = 900.0;

  /// M3U8 ファイルヘッダ
  static const String m3u8Header = '#EXTM3U';

  /// M3U8 曲情報行プレフィックス
  static const String m3u8ExtInfPrefix = '#EXTINF:';

  /// M3U8 プレイリスト名行プレフィックス
  static const String m3u8PlaylistPrefix = '#PLAYLIST:';

  /// Android ホームウィジェット連携用 MethodChannel 名
  static const String homeWidgetChannelName =
      'com.simpleaudio.simple_audio_player/widget';

  /// ホームウィジェットへ転送するアニメーションフレームの最大枚数
  static const int widgetMaxFrameCount = 8;

  /// ホームウィジェット用キャッシュ画像の1辺あたり最大ピクセルサイズ
  static const int widgetFramePixelSize = 112;

  /// ホームウィジェットの ViewFlipper 最小切り替え間隔（ミリ秒）
  static const int widgetMinFlipIntervalMs = 80;

  /// ホームウィジェットの ViewFlipper 最大切り替え間隔（ミリ秒）
  static const int widgetMaxFlipIntervalMs = 2000;

  /// 前回再生した楽曲ファイルパスの設定保存キー
  static const String lastPlaybackTrackPathKey = 'last_playback_track_path';

  /// 前回再生していたキュー内楽曲パス一覧の設定保存キー
  static const String lastPlaybackQueuePathsKey = 'last_playback_queue_paths';

  /// 前回再生位置（ミリ秒）の設定保存キー
  static const String lastPlaybackPositionMsKey = 'last_playback_position_ms';
}
