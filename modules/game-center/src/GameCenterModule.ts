import { requireOptionalNativeModule } from 'expo';

import type { GameCenterModuleType } from './GameCenter.types';

export default requireOptionalNativeModule<GameCenterModuleType>('GameCenter');
