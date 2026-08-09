import { SettingsIcon, userHasRight, type SessionUser, type ServicePlugin } from '@holisdk/ui';
import { Config } from './Config';
import './i18n';

// Configuration is the admin counterpart of the Permissions tab: one central place for every
// service's settings (the rights standard's mirror, for values instead of groups). It is gated by
// the holistic dashboard's own declared right (setup/holistic.json → hp_holistic_config), matching
// the backend router. That right isn't this tab's own hp_config_* convention, so it supplies its
// own `visible` gate — admins always see it, and so does any non-admin granted the right.
const plugin: ServicePlugin = {
  id: 'config',
  displayName: 'Configuration',
  icon: SettingsIcon,
  order: 90,
  visible: (user: SessionUser) => userHasRight(user, 'hp_holistic_config'),
  Component: Config,
};

export default plugin;
