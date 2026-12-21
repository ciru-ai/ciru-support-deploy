import { issue } from '../lib/invites.js';
const days = process.env.SUPPORT_INVITE_DAYS;
console.log(await issue(process.env.SUPPORT_INVITE_SECRET, days === undefined ? undefined : Number(days)));
