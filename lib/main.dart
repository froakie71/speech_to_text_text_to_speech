import 'package:flutter/material.dart';
import 'screens/home_screen.dart';
import 'screens/tts_screen.dart';

void main() {
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  // This widget is the root of your application.
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Speech to Text (Web)',
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: Colors.teal,
          brightness: Brightness.light,
        ),
        textTheme: Typography.blackMountainView,
      ),
      routes: {
        '/tts': (_) => const TtsScreen(),
      },
      home: const HomeScreen(),
    );
  }
}
