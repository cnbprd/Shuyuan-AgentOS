import { AbilityConstant, UIAbility, Want } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { deviceInfo } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN = 0x0000;

export default class EntryAbility extends UIAbility {
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(DOMAIN, 'shuyuan-tile', '%{public}s', 'EntryAbility onCreate');
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    try {
      const mainWindow = windowStage.getMainWindowSync();
      const isPc = deviceInfo.deviceType === deviceInfo.DeviceTypes.TYPE_2IN1;
      if (isPc) {
        mainWindow.maximize().catch((err: Error) => {
          hilog.warn(DOMAIN, 'shuyuan-tile', 'maximize failed: %{public}s', err.message);
        });
      } else {
        mainWindow.setWindowLayoutFullScreen(true).catch((err: Error) => {
          hilog.warn(DOMAIN, 'shuyuan-tile', 'fullscreen failed: %{public}s', err.message);
        });
        mainWindow.setWindowSystemBarEnable([]).catch((err: Error) => {
          hilog.warn(DOMAIN, 'shuyuan-tile', 'hide bars failed: %{public}s', err.message);
        });
        mainWindow.setWindowSystemBarProperties({
          statusBarColor: '#07090C',
          statusBarContentColor: '#FFFFFF',
          navigationBarColor: '#07090C',
          navigationBarContentColor: '#FFFFFF'
        }).catch((err: Error) => {
          hilog.warn(DOMAIN, 'shuyuan-tile', 'system bar failed: %{public}s', err.message);
        });
      }
    } catch (err) {
      hilog.warn(DOMAIN, 'shuyuan-tile', 'window setup failed: %{public}s', JSON.stringify(err));
    }

    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        hilog.error(DOMAIN, 'shuyuan-tile', 'loadContent failed: %{public}s', JSON.stringify(err));
        return;
      }
      hilog.info(DOMAIN, 'shuyuan-tile', '%{public}s', 'loadContent ok');
    });
  }
}
