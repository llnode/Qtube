import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { QtubeQidService } from '../qid/QtubeQidService';
import { QTUBE_LEGAL_VERSION } from './QtubeLegalDocuments';

export const ONBOARDING_COMPLETED_KEY = 'qtubeOnboardingCompleted';
export const LEGAL_ACCEPTED_KEY = 'qtubeLegalAccepted';

const PREF_NAME = 'qtube-onboarding';
const KEY_COMPLETED = 'completedV1';
const KEY_LEGAL_ACCEPTED = 'legalAcceptedV1';
const KEY_LEGAL_VERSION = 'legalVersion';
const KEY_ACCEPTED_AT = 'acceptedAt';

export class OnboardingPreferences {
  private static loaded: boolean = false;

  static async load(context: common.Context): Promise<boolean> {
    let completed = false;
    let legalAccepted = false;
    try {
      const store = await preferences.getPreferences(context, { name: PREF_NAME });
      completed = (await store.get(KEY_COMPLETED, false)) === true;
      legalAccepted = (await store.get(KEY_LEGAL_ACCEPTED, false)) === true;
      if (!completed && QtubeQidService.isSignedIn()) {
        // Existing users who already signed in with QID before this welcome gate skip onboarding.
        completed = true;
        await store.put(KEY_COMPLETED, true);
        await store.flush();
      }
    } catch (_) {
      completed = QtubeQidService.isSignedIn();
    }
    OnboardingPreferences.loaded = true;
    AppStorage.setOrCreate(ONBOARDING_COMPLETED_KEY, completed);
    AppStorage.setOrCreate(LEGAL_ACCEPTED_KEY, legalAccepted);
    return completed;
  }

  static isLoaded(): boolean {
    return OnboardingPreferences.loaded;
  }

  static isCompleted(): boolean {
    return AppStorage.get<boolean>(ONBOARDING_COMPLETED_KEY) === true || QtubeQidService.isSignedIn();
  }

  static async markCompleted(context: common.Context, legalAccepted: boolean = true): Promise<void> {
    AppStorage.setOrCreate(ONBOARDING_COMPLETED_KEY, true);
    if (legalAccepted) {
      AppStorage.setOrCreate(LEGAL_ACCEPTED_KEY, true);
    }
    try {
      const store = await preferences.getPreferences(context, { name: PREF_NAME });
      await store.put(KEY_COMPLETED, true);
      if (legalAccepted) {
        await store.put(KEY_LEGAL_ACCEPTED, true);
        await store.put(KEY_LEGAL_VERSION, QTUBE_LEGAL_VERSION);
        await store.put(KEY_ACCEPTED_AT, Date.now());
      }
      await store.flush();
    } catch (_) {
      // AppStorage already updated for current session.
    }
  }
}
