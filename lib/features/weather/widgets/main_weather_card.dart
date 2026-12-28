import 'package:flutter/material.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:intl/intl.dart';
import 'package:agrinova/utils/weather_utils.dart';

/// Widget untuk menampilkan kartu cuaca utama dengan gradient dinamis
class MainWeatherCard extends StatelessWidget {
  final Map<String, dynamic> currentWeather;
  final String? detailedLocation;
  final bool isRealTimeGps;
  final VoidCallback? onRefresh;
  final DateTime? fetchedAt;

  const MainWeatherCard({
    super.key,
    required this.currentWeather,
    this.detailedLocation,
    this.isRealTimeGps = true,
    this.onRefresh,
    this.fetchedAt,
  });

  DateTime _resolveObservationDate() {
    final dt = currentWeather['dt'];
    if (dt is int) {
      return DateTime.fromMillisecondsSinceEpoch(dt * 1000);
    }
    if (dt is num) {
      return DateTime.fromMillisecondsSinceEpoch(dt.toInt() * 1000);
    }
    return fetchedAt ?? DateTime.now();
  }

  String _formatDate(DateTime date) {
    try {
      return DateFormat('EEEE, d MMMM yyyy', 'id_ID').format(date);
    } catch (_) {
      return DateFormat('EEEE, d MMMM yyyy').format(date);
    }
  }

  @override
  Widget build(BuildContext context) {
    final main = currentWeather['main'];
    final weatherList = currentWeather['weather'];
    final weather = (weatherList is List && weatherList.isNotEmpty && weatherList[0] is Map)
        ? Map<String, dynamic>.from(weatherList[0] as Map)
        : null;

    if (main == null || weather == null) return const SizedBox();
    final weatherMain = weather['main'] as String?;
    final gradientColors = _getWeatherGradient(weatherMain);
    final observationDate = _resolveObservationDate();

    String locationText = detailedLocation?.isNotEmpty == true
        ? detailedLocation!
        : currentWeather['name'] ?? '-';

    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: gradientColors,
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(24),
        boxShadow: [
          BoxShadow(
            color: gradientColors[0].withValues(alpha: 0.4),
            blurRadius: 15,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: Column(
        children: [
          // Location
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                isRealTimeGps ? Icons.location_on : Icons.location_off,
                color: isRealTimeGps ? Colors.white70 : Colors.amber.shade200,
                size: 18
              ),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  locationText,
                  style: TextStyle(
                    color: isRealTimeGps ? Colors.white : Colors.amber.shade100,
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                  ),
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (onRefresh != null) ...[
                const SizedBox(width: 8),
                GestureDetector(
                  onTap: onRefresh,
                  child: const Icon(Icons.refresh, color: Colors.white, size: 20),
                ),
              ],
            ],
          ),
          const SizedBox(height: 8),
          // Date
          Text(
            _formatDate(observationDate),
            style: const TextStyle(color: Colors.white70, fontSize: 14),
          ),
          const SizedBox(height: 12),
          // Weather Icon & Temperature Row
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              weather['icon'] != null
                  ? CachedNetworkImage(
                      imageUrl:
                          'https://openweathermap.org/img/wn/${weather['icon']}@4x.png',
                      width: 80,
                      height: 80,
                      placeholder: (context, url) => Icon(
                        _getWeatherIcon(weatherMain),
                        size: 60,
                        color: Colors.white70,
                      ),
                      errorWidget: (context, url, error) => Icon(
                        _getWeatherIcon(weatherMain),
                        size: 60,
                        color: Colors.white,
                      ),
                    )
                  : Icon(
                      _getWeatherIcon(weatherMain),
                      size: 60,
                      color: Colors.white,
                    ),
              const SizedBox(width: 16),
              Text(
                '${main['temp'].toStringAsFixed(0)}°C',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 48,
                  fontWeight: FontWeight.bold,
                  height: 1.0,
                ),
              ),
            ],
          ),
          // Description
          Text(
            WeatherUtils.translateWeather(weather['description']),
            style: const TextStyle(
              color: Colors.white,
              fontSize: 18,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 16),
          // Info Items
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              WeatherInfoItem(
                icon: Icons.water_drop,
                value: '${main['humidity']}%',
                label: 'Kelembaban',
              ),
              WeatherInfoItem(
                icon: Icons.air,
                value: '${currentWeather['wind']?['speed'] ?? '-'} m/s',
                label: 'Angin',
              ),
              WeatherInfoItem(
                icon: Icons.thermostat,
                value: '${(main['feels_like'] as num?)?.toStringAsFixed(0) ?? '-'}°',
                label: 'Terasa',
              ),
            ],
          ),
        ],
      ),
    );
  }

  List<Color> _getWeatherGradient(String? weatherMain) {
    switch (weatherMain?.toLowerCase()) {
      case 'clear':
        return [const Color(0xFFFF8C00), const Color(0xFFFFD700)];
      case 'clouds':
        return [const Color(0xFF546E7A), const Color(0xFF90A4AE)];
      case 'rain':
      case 'drizzle':
        return [const Color(0xFF1565C0), const Color(0xFF42A5F5)];
      case 'thunderstorm':
        return [const Color(0xFF37474F), const Color(0xFF546E7A)];
      case 'snow':
        return [const Color(0xFFB3E5FC), const Color(0xFFE1F5FE)];
      case 'mist':
      case 'haze':
      case 'fog':
        return [const Color(0xFF78909C), const Color(0xFFB0BEC5)];
      default:
        return [const Color(0xff1B5E20), const Color(0xff4CAF50)];
    }
  }

  IconData _getWeatherIcon(String? weatherMain) {
    switch (weatherMain?.toLowerCase()) {
      case 'clear':
        return Icons.wb_sunny;
      case 'clouds':
        return Icons.cloud;
      case 'rain':
      case 'drizzle':
        return Icons.grain;
      case 'thunderstorm':
        return Icons.flash_on;
      case 'snow':
        return Icons.ac_unit;
      case 'mist':
      case 'haze':
      case 'fog':
        return Icons.blur_on;
      default:
        return Icons.wb_cloudy;
    }
  }
}

/// Widget kecil untuk menampilkan info cuaca (humidity, wind, feels like)
class WeatherInfoItem extends StatelessWidget {
  final IconData icon;
  final String value;
  final String label;

  const WeatherInfoItem({
    super.key,
    required this.icon,
    required this.value,
    required this.label,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Icon(icon, color: Colors.white70, size: 24),
        const SizedBox(height: 4),
        Text(
          value,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 16,
            fontWeight: FontWeight.bold,
          ),
        ),
        Text(
          label,
          style: const TextStyle(color: Colors.white70, fontSize: 12),
        ),
      ],
    );
  }
}
