import type { NativeModule } from 'expo';

export type AuthenticationEvent = {
  authenticated: boolean;
  error?: string;
};

export type GameCenterModuleType = NativeModule<{
  onAuthenticationChanged(event: AuthenticationEvent): void;
}> & {
  authenticate(): Promise<boolean>;
  submitDailyTime(milliseconds: number, date: string): Promise<void>;
  showLeaderboard(): Promise<void>;
};
