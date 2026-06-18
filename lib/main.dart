import 'package:flutter/material.dart';
import 'package:nav_vision/camerareader.dart';
import 'package:nav_vision/home.dart';
import 'package:nav_vision/navigation.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const NavVision());
}

class NavVision extends StatelessWidget {
  const NavVision({super.key});

  @override
  Widget build(BuildContext context) {
    return const MaterialApp(
      debugShowCheckedModeBanner: false,
      home: HomeScreen(),
    );
  }
}
