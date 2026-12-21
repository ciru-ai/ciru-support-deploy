import { issue } from '../lib/invites.js';
console.log(await issue(process.env.SUPPORT_INVITE_SECRET));
