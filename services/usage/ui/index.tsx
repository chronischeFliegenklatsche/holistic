import { GaugeIcon, userHasRight, type SessionUser, type ServicePlugin } from '@holisdk/ui';
import { Usage } from './Usage';
import './i18n';

// Consumption is the third central admin surface, alongside Rights (privleg) and Configuration:
// one place to see every service's resource use — AI tokens, compute and storage — so load and
// capacity are judged across the whole landscape. It is gated by the holistic dashboard's own
// declared right (setup/holistic.json → hp_holistic_usage), matching the backend router. That right
// isn't this tab's own hp_usage_* convention, so it supplies its own `visible` gate — admins always
// see it, and so does any non-admin granted the right.
const plugin: ServicePlugin = {
  id: 'usage',
  displayName: 'Consumption',
  icon: GaugeIcon,
  order: 91,
  visible: (user: SessionUser) => userHasRight(user, 'hp_holistic_usage'),
  Component: Usage,
};

export default plugin;
