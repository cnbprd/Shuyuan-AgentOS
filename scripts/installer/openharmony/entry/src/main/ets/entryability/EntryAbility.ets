import { AbilityConstant, UIAbility, Want } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN = 0x0000;

export default class EntryAbility extends UIAbility {
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(DOMAIN, 'shuyuan-usbmaker', '%{public}s', 'EntryAbility onCreate');
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    const mainWindow = windowStage.getMainWindowSync();
    mainWindow.setWindowLayoutFullScreen(false).catch((err: Error) => {
      hilog.warn(DOMAIN, 'shuyuan-usbmaker', 'layout failed: %{public}s', err.message);
    });
    mainWindow.setWindowSystemBarProperties({
      statusBarColor: '#07090C',
      statusBarContentColor: '#FFFFFF',
      navigationBarColor: '#07090C',
      navigationBarContentColor: '#FFFFFF'
    }).catch((err: Error) => {
      hilog.warn(DOMAIN, 'shuyuan-usbmaker', 'system bar failed: %{public}s', err.message);
    });
    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        hilog.error(DOMAIN, 'shuyuan-usbmaker', 'loadContent failed: %{public}s', JSON.stringify(err));
        return;
      }
      hilog.info(DOMAIN, 'shuyuan-usbmaker', '%{public}s', 'loadContent ok');
    });
  }
}