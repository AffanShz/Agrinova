import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:agrinova/core/constants/colors.dart';
import 'package:agrinova/utils/app_page_route.dart';

// Screens
import 'package:agrinova/features/home/screens/home_screen.dart';
import 'package:agrinova/features/calendar/screens/calendar_screen.dart';
import 'package:agrinova/features/tips/screens/tips_screen.dart';
import 'package:agrinova/features/settings/screens/settings_screen.dart';
import 'package:agrinova/features/scanner/screens/scanner_screen.dart';

// BLoCs
import 'package:agrinova/features/home/bloc/home_bloc.dart';
import 'package:agrinova/features/calendar/bloc/calendar_bloc.dart';
import 'package:agrinova/features/tips/bloc/tips_bloc.dart';

// Repositories
import 'package:agrinova/data/repositories/weather_repository.dart';
import 'package:agrinova/data/repositories/calendar_repository.dart';
import 'package:agrinova/data/repositories/tips_repository.dart';

// Services
import 'package:agrinova/core/services/cache_service.dart';

class MainScreen extends StatefulWidget {
  const MainScreen({super.key});

  @override
  State<MainScreen> createState() => _MainScreenState();
}

class _MainScreenState extends State<MainScreen> {
  int _selectedIndex = 0;

  void _onItemTapped(int index) {
    setState(() {
      _selectedIndex = index;
    });
  }

  Widget _buildNavItem(
      int index, IconData icon, IconData activeIcon, String label) {
    final isSelected = _selectedIndex == index;
    return Expanded(
      child: InkWell(
        onTap: () => _onItemTapped(index),
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Soft pill behind the icon marks the active tab.
              // AnimatedContainer keeps the color change on the compositor-friendly path.
              AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                curve: Curves.easeOutQuart,
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
                decoration: BoxDecoration(
                  color: isSelected
                      ? AppColors.primaryGreen.withValues(alpha: 0.10)
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: AnimatedScale(
                  scale: isSelected ? 1.1 : 1.0,
                  duration: const Duration(milliseconds: 200),
                  curve: Curves.easeOutQuart,
                  child: Icon(
                    isSelected ? activeIcon : icon,
                    color: isSelected ? AppColors.primaryGreen : Colors.grey,
                    size: 24,
                  ),
                ),
              ),
              const SizedBox(height: 2),
              AnimatedDefaultTextStyle(
                duration: const Duration(milliseconds: 200),
                curve: Curves.easeOutQuart,
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                  color: isSelected ? AppColors.primaryGreen : Colors.grey,
                ),
                child: Text(
                  label,
                  overflow: TextOverflow.ellipsis,
                  maxLines: 1,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: IndexedStack(
        index: _selectedIndex,
        children: [
          // Home Screen dengan BlocProvider
          BlocProvider(
            create: (context) => HomeBloc(
              weatherRepository: context.read<WeatherRepository>(),
              cacheService: CacheService(),
            )..add(LoadHomeData()),
            child: HomeScreen(
              onTabChange: _onItemTapped,
            ),
          ),

          // Calendar Screen dengan BlocProvider
          BlocProvider(
            create: (context) => CalendarBloc(
              calendarRepository: context.read<CalendarRepository>(),
            )..add(LoadSchedules()),
            child: const CalendarScreen(),
          ),

          // Tips Screen dengan BlocProvider
          BlocProvider(
            create: (context) => TipsBloc(
              tipsRepository: context.read<TipsRepository>(),
            )..add(LoadTips()),
            child: const TipsScreen(),
          ),

          // Settings Screen
          const SettingsScreen(),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        heroTag: 'mainScannerFab',
        onPressed: () {
          Navigator.push(
            context,
            AppPageRoute(page: const ScannerScreen()),
          );
        },
        backgroundColor: AppColors.primaryGreen,
        shape: const CircleBorder(),
        child: const Icon(Icons.camera_alt, color: Colors.white, size: 28),
      ),
      floatingActionButtonLocation: FloatingActionButtonLocation.centerDocked,
      bottomNavigationBar: BottomAppBar(
        padding: EdgeInsets.zero,
        height: null,
        shape: const CircularNotchedRectangle(),
        notchMargin: 8,
        child: SafeArea(
          top: false,
          child: SizedBox(
            height: 60,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceAround,
              children: [
                _buildNavItem(
                    0, Icons.home_outlined, Icons.home, 'home.nav_home'.tr()),
                _buildNavItem(1, Icons.calendar_today_outlined,
                    Icons.calendar_today, 'home.nav_calendar'.tr()),
                const SizedBox(width: 48),
                _buildNavItem(2, Icons.lightbulb_outline, Icons.lightbulb,
                    'home.nav_tips'.tr()),
                _buildNavItem(3, Icons.settings_outlined, Icons.settings,
                    'home.nav_settings'.tr()),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
