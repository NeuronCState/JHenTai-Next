import 'package:flutter/material.dart';
import 'package:jhentai/src/config/theme_config.dart';
import 'package:jhentai/src/config/ui_config.dart';

class BlankPage extends StatelessWidget {
  const BlankPage({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Material(
      color: UIConfig.backGroundColor(context),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              ThemeConfig.isApple ? 'JHenTai-Next' : 'J',
              style: TextStyle(
                  color: UIConfig.jHentaiIconColor(context),
                  fontSize: ThemeConfig.isApple ? 72 : 120,
                  fontWeight: FontWeight.w600),
            ),
          ),
        ),
      ),
    );
  }
}
