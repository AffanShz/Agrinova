part of 'home_bloc.dart';

/// States untuk Home BLoC
abstract class HomeState extends Equatable {
  const HomeState();

  @override
  List<Object?> get props => [];
}

/// State awal sebelum data dimuat
class HomeInitial extends HomeState {}

/// State saat sedang memuat data
class HomeLoading extends HomeState {
  /// Apakah ini loading dari cache (true) atau full loading (false)
  final bool isRefreshing;

  const HomeLoading({this.isRefreshing = false});

  @override
  List<Object?> get props => [isRefreshing];
}

/// State saat data berhasil dimuat
class HomeLoaded extends HomeState {
  /// Data cuaca saat ini dari API atau cache (null jika tidak tersedia)
  final Map<String, dynamic>? currentWeather;

  /// List data forecast cuaca
  final List<dynamic> forecastList;

  /// Sumber data cuaca saat ini (live, cached, unavailable)
  final WeatherDataSource currentSource;

  /// Sumber data prakiraan cuaca (live, cached, unavailable)
  final WeatherDataSource forecastSource;

  /// Lokasi detail (alamat lengkap)
  final String? detailedLocation;

  /// Lokasi singkat (kecamatan, kab/kota, provinsi)
  final String? shortLocation;

  /// Waktu terakhir data disinkronkan
  final DateTime? lastSyncTime;

  /// Apakah koneksi/mode online aktif (false jika mode offline aktif atau pengambilan data gagal)
  final bool isOnline;

  /// Pesan alert/rekomendasi tanaman berdasarkan cuaca
  final String? alertMessage;

  /// Apakah lokasi menggunakan GPS real-time
  final bool isRealTimeGps;

  const HomeLoaded({
    required this.currentWeather,
    required this.forecastList,
    this.currentSource = WeatherDataSource.live,
    this.forecastSource = WeatherDataSource.live,
    this.detailedLocation,
    this.shortLocation,
    this.lastSyncTime,
    this.isOnline = true,
    this.alertMessage,
    this.isRealTimeGps = false,
  });

  @override
  List<Object?> get props => [
        currentWeather,
        forecastList,
        currentSource,
        forecastSource,
        detailedLocation,
        shortLocation,
        lastSyncTime,
        isOnline,
        alertMessage,
        isRealTimeGps,
      ];

  /// Copy with method untuk update partial state
  HomeLoaded copyWith({
    Map<String, dynamic>? currentWeather,
    List<dynamic>? forecastList,
    WeatherDataSource? currentSource,
    WeatherDataSource? forecastSource,
    String? detailedLocation,
    String? shortLocation,
    DateTime? lastSyncTime,
    bool? isOnline,
    String? alertMessage,
    bool? isRealTimeGps,
  }) {
    return HomeLoaded(
      currentWeather: currentWeather ?? this.currentWeather,
      forecastList: forecastList ?? this.forecastList,
      currentSource: currentSource ?? this.currentSource,
      forecastSource: forecastSource ?? this.forecastSource,
      detailedLocation: detailedLocation ?? this.detailedLocation,
      shortLocation: shortLocation ?? this.shortLocation,
      lastSyncTime: lastSyncTime ?? this.lastSyncTime,
      isOnline: isOnline ?? this.isOnline,
      alertMessage: alertMessage ?? this.alertMessage,
      isRealTimeGps: isRealTimeGps ?? this.isRealTimeGps,
    );
  }
}

/// State saat terjadi error
class HomeError extends HomeState {
  /// Pesan error untuk ditampilkan ke user
  final String message;

  const HomeError({required this.message});

  @override
  List<Object?> get props => [message];
}
