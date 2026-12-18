const fs = require('fs');
const mongoose = require('mongoose');
const AppUser = require('../models/app_user.model');
const Conversation = require('./models/conversation.model');
const Report = require('./models/report.model');
const Story = require('./models/story.model');
const StoryView = require('./models/story_view.model');
const hub = require('./hub');
const media = require('./media');
const privacy = require('./privacy');
const reports = require('./reports');
const service = require('./service');
const storage = require('./storage');

// Stories: text, photo or short video posts that disappear after 24 hours.
//
// "People you chat with" means both people have sent the other a message in a
// one-to-one chat, so a stranger cannot push stories at someone by writing to
// them. Every read goes through visibleTo, which answers "not found" for
// anything the caller may not see.

const { MessagingError, isId } = service;

const TTL_MS = 24 * 60 * 60 * 1000;
const PURGE_EVERY_MS = 10 * 60 * 1000;
const MAX_ACTIVE = 10;
const MAX_AUDIENCE = 1000;
const MAX_VIDEO_MS = 30 * 1000;
// Phones often record a moment past the length they were asked for.
const VIDEO_GRACE_MS = 1000;
const MAX_VIDEO_BYTES = 20 * 1024 * 1024;

// Photo and video stories stop when the disk runs low, so they can never
// take the rest of the server down.
const disk = {
  minFreeBytes: 2 * 1024 * 1024 * 1024,
  freeBytes: async () => {
    const s = await fs.promises.statfs(storage.tmpDir());
    return s.bavail * s.bsize;
  },
};

const NOT_FOUND = () => new MessagingError(404, 'This story is no longer available.', 'NOT_FOUND');
const bad = (message, code = 'BAD_INPUT') => new MessagingError(400, message, code);
const oid = (id) => new mongoose.Types.ObjectId(String(id));
const same = (a, b) => String(a) === String(b);

const AUTHOR_FIELDS = { ...privacy.USER_FIELDS, messagingSuspendedUntil: 1 };

const personDto = (u) => ({ id: String(u._id), phone: u.sipUsername, displayName: u.displayName || null });

// ---- who can see what

// Ids of the people userId chats with (both have written to the other).
const contactsOf = async (userId) =>
  [...(await privacy.directTies(userId))].filter(([, t]) => t.mine && t.theirs).map(([id]) => id);

const inAudience = (story, userId) => {
  const listed = story.audienceIds.some((id) => same(id, userId));
  if (story.audience === 'only') return listed;
  return story.audience === 'except' ? !listed : true;
};

// The people among ids who are on neither side of a block with userId.
const unblocked = async (userId, ids) => {
  const users = await AppUser.find({ _id: { $in: [userId, ...ids] } }, AUTHOR_FIELDS).lean();
  const byId = new Map(users.map((u) => [String(u._id), u]));
  const me = byId.get(String(userId));
  return ids
    .map((id) => byId.get(String(id)))
    .filter((u) => u && !privacy.hasBlocked(me, u._id) && !privacy.hasBlocked(u, userId));
};

const suspended = (u, now) => !!u.messagingSuspendedUntil && u.messagingSuspendedUntil > now;

// Authors whose stories userId may see, as user records.
const authorsFor = async (userId, ids, now) => (await unblocked(userId, ids)).filter((u) => !suspended(u, now));

// The live story with this id, when userId may see it.
const visibleTo = async (userId, storyId) => {
  if (!isId(String(storyId))) throw NOT_FOUND();
  const now = new Date();
  const story = await Story.findOne({ _id: storyId, expiresAt: { $gt: now } }).lean();
  if (!story) throw NOT_FOUND();
  if (same(story.authorId, userId)) return story;
  const conv = await Conversation.findOne({ directKey: Conversation.directKeyFor(userId, story.authorId) }, { members: 1 }).lean();
  if (!conv || !conv.members.every((m) => m.sent) || !inAudience(story, userId)) throw NOT_FOUND();
  if (!(await authorsFor(userId, [story.authorId], now)).length) throw NOT_FOUND();
  return story;
};

const visibleToOther = async (userId, storyId) => {
  const story = await visibleTo(userId, storyId);
  if (same(story.authorId, userId)) throw bad('This is your own story.', 'SELF');
  return story;
};

const ownStory = async (userId, storyId) => {
  const story = await visibleTo(userId, storyId);
  if (!same(story.authorId, userId)) throw NOT_FOUND();
  return story;
};

// ---- reading

const storyDto = (s, extra = {}) => {
  let file = null;
  if (s.file) {
    const { url, expiresAt } = storage.signedStoryPath(s._id);
    const { mime, size, width, height, durationMs } = s.file;
    file = { mime, size, width, height, durationMs, url, urlExpiresAt: expiresAt };
  }
  return {
    id: String(s._id),
    type: s.type,
    text: s.text,
    color: s.color,
    file,
    createdAt: s.createdAt,
    expiresAt: s.expiresAt,
    ...extra,
  };
};

// Views userId may know about: the viewer shared read receipts then, both
// share them now, and neither has blocked the other. Newest first.
const knownViews = async (userId, storyIds) => {
  const views = await StoryView.find({ storyId: { $in: storyIds }, shown: true }).sort({ createdAt: -1 }).lean();
  if (!views.length) return { views: [], users: new Map() };
  const users = await privacy.loadUsers([userId, ...views.map((v) => v.userId)]);
  const view = await privacy.viewFor(userId, users);
  return { views: views.filter((v) => view.reads(v.userId)), users };
};

// The caller's own stories, then each person with stories to see: unseen
// first, then the most recent. Stories of one person run oldest first.
const listStories = async (userId) => {
  const now = new Date();
  const contacts = await contactsOf(userId);
  const all = await Story.find({ authorId: { $in: [userId, ...contacts] }, expiresAt: { $gt: now } }).sort({ _id: 1 }).lean();
  const own = all.filter((s) => same(s.authorId, userId));
  const others = all.filter((s) => !same(s.authorId, userId) && inAudience(s, userId));

  const [authors, seen, known] = await Promise.all([
    authorsFor(userId, [...new Set(others.map((s) => String(s.authorId)))], now),
    StoryView.find({ userId, storyId: { $in: others.map((s) => s._id) } }, { storyId: 1 }).lean(),
    knownViews(userId, own.map((s) => s._id)),
  ]);
  const viewed = new Set(seen.map((v) => String(v.storyId)));
  const counts = new Map();
  for (const v of known.views) counts.set(String(v.storyId), (counts.get(String(v.storyId)) || 0) + 1);

  const people = authors.map((u) => ({
    user: personDto(u),
    stories: others.filter((s) => same(s.authorId, u._id)).map((s) => storyDto(s, { viewed: viewed.has(String(s._id)) })),
  }));
  const unseen = (p) => p.stories.some((s) => !s.viewed);
  const latest = (p) => p.stories[p.stories.length - 1].createdAt;
  people.sort((a, b) => unseen(b) - unseen(a) || latest(b) - latest(a));
  return { own: own.map((s) => storyDto(s, { viewCount: counts.get(String(s._id)) || 0, audience: s.audience })), people };
};

// Records that userId saw the story. Their own stories are not counted.
const viewStory = async (userId, storyId) => {
  const story = await visibleTo(userId, storyId);
  if (same(story.authorId, userId)) return;
  const me = await AppUser.findById(userId, { messagingPrivacy: 1 }).lean();
  try {
    await StoryView.updateOne(
      { storyId: story._id, userId },
      { $setOnInsert: { shown: privacy.settingsOf(me).readReceipts } },
      { upsert: true }
    );
  } catch (err) {
    if (err.code !== 11000) throw err; // Two devices at once: already recorded.
  }
};

const listViewers = async (userId, storyId) => {
  const story = await ownStory(userId, storyId);
  const me = await AppUser.findById(userId, { messagingPrivacy: 1 }).lean();
  const { views, users } = await knownViews(userId, [story._id]);
  return {
    // The app explains an empty list when the author turned read receipts off.
    readReceipts: privacy.settingsOf(me).readReceipts,
    viewers: views.map((v) => ({ user: personDto(users.get(String(v.userId))), at: v.createdAt })),
  };
};

// ---- who sees my stories (applies to stories posted from now on)

const settingsOf = (u) => {
  const a = u?.messagingStoryAudience || {};
  return {
    mode: Story.AUDIENCES.includes(a.mode) ? a.mode : 'chats',
    except: (a.except || []).map(String),
    only: (a.only || []).map(String),
  };
};

const getSettings = async (userId) => {
  const u = await AppUser.findById(userId, { messagingStoryAudience: 1 }).lean();
  const people = await unblocked(userId, await contactsOf(userId));
  return {
    ...settingsOf(u),
    people: people.map(personDto).sort((a, b) => (a.displayName || a.phone).localeCompare(b.displayName || b.phone)),
  };
};

const updateSettings = async (userId, { mode, userIds } = {}) => {
  if (!Story.AUDIENCES.includes(mode)) throw bad('mode must be chats, except or only.');
  const set = { 'messagingStoryAudience.mode': mode };
  if (mode !== 'chats') {
    if (!Array.isArray(userIds) || userIds.length > MAX_AUDIENCE || !userIds.every((id) => isId(id))) {
      throw bad('userIds must be a list of people.');
    }
    const ids = [...new Set(userIds.map((id) => id.toLowerCase()))];
    if (!ids.length) throw bad('Choose at least one person.', 'NO_ONE');
    set[`messagingStoryAudience.${mode}`] = ids.map(oid);
  }
  await AppUser.updateOne({ _id: userId }, { $set: set });
  return getSettings(userId);
};

// ---- posting and deleting

// Tells the open apps of everyone who can see this story, and the author's own
// devices, to load the list again. The story is already stored or erased by
// then, so a failure here must not fail the request.
const nudge = async (story) => {
  try {
    const people = await unblocked(story.authorId, (await contactsOf(story.authorId)).filter((id) => inAudience(story, id)));
    hub.emitToUsers([story.authorId, ...people.map((u) => u._id)], { type: 'stories' });
  } catch (err) {
    console.error('Story update not sent:', err.name);
  }
};

const cleanText = (text, required) => {
  if (text !== undefined && text !== null && typeof text !== 'string') throw bad('The text must be text.');
  const body = (text || '').trim();
  if (required && !body) throw bad('Write something first.');
  if (body.length > Story.MAX_TEXT) throw bad(`Stories can be at most ${Story.MAX_TEXT} characters.`, 'TOO_LONG');
  return body || null;
};

const tooMany = () => new MessagingError(409, `You can have up to ${MAX_ACTIVE} stories at a time. Delete one to post another.`, 'STORY_LIMIT');

const activeIds = (userId) =>
  Story.find({ authorId: userId, expiresAt: { $gt: new Date() } }, { _id: 1 }).sort({ _id: 1 }).lean();

const findPosted = async (userId, clientId) => {
  if (typeof clientId !== 'string' || !service.CLIENT_ID.test(clientId)) throw bad('Invalid clientId.');
  return Story.findOne({ authorId: userId, clientId }).lean();
};

// Checks to make before accepting an upload.
const assertCanPost = async (userId, { file = false } = {}) => {
  await service.assertCanSend(userId);
  if ((await activeIds(userId)).length >= MAX_ACTIVE) throw tooMany();
  if (file && (await disk.freeBytes()) < disk.minFreeBytes) {
    throw new MessagingError(507, 'Photo and video stories are paused for now. Text stories still work.', 'STORAGE_LOW');
  }
};

const save = async (userId, fields) => {
  const me = await AppUser.findById(userId, { messagingStoryAudience: 1 }).lean();
  const settings = settingsOf(me);
  let story;
  try {
    story = await Story.create({
      ...fields,
      authorId: userId,
      audience: settings.mode,
      audienceIds: settings.mode === 'chats' ? [] : settings[settings.mode],
      expiresAt: new Date(Date.now() + TTL_MS),
    });
  } catch (err) {
    if (err.code !== 11000) throw err;
    return { story: await Story.findOne({ authorId: userId, clientId: fields.clientId }).lean(), created: false };
  }
  // Posts made at the same moment can each pass the limit check: drop the extra.
  if ((await activeIds(userId)).findIndex((s) => same(s._id, story._id)) >= MAX_ACTIVE) {
    await Story.deleteOne({ _id: story._id });
    throw tooMany();
  }
  await nudge(story);
  return { story, created: true };
};

const result = ({ story, created }) => ({ story: storyDto(story, { viewCount: 0, audience: story.audience }), created });

const postText = async (userId, { clientId, text, color = 'purple' } = {}) => {
  const posted = await findPosted(userId, clientId);
  if (posted) return result({ story: posted, created: false });
  const body = cleanText(text, true);
  if (!Story.COLORS.includes(color)) throw bad('Unknown colour.');
  await assertCanPost(userId);
  return result(await save(userId, { clientId, type: 'text', text: body, color }));
};

// Posts an uploaded photo or video, already on disk at tmpPath, with its
// metadata removed. Removes tmpPath in every case.
const postFile = async (userId, kind, tmpPath, { clientId, text } = {}) => {
  let storageKey = null;
  let kept = false;
  try {
    const posted = await findPosted(userId, clientId);
    if (posted) return result({ story: posted, created: false });
    const caption = cleanText(text, false);
    await assertCanPost(userId, { file: true });
    let info;
    try {
      info = media.prepare(kind, tmpPath);
    } catch (err) {
      if (err instanceof media.MediaError) throw new MessagingError(err.status, err.message, err.code);
      throw err;
    }
    if (kind === 'video') {
      if (info.size > MAX_VIDEO_BYTES) throw new MessagingError(413, 'Story videos can be at most 20 MB.', 'TOO_LARGE');
      if (!info.durationMs) throw bad('The length of this video could not be read. Try another one.', 'BAD_VIDEO');
      if (info.durationMs > MAX_VIDEO_MS + VIDEO_GRACE_MS) throw bad('Story videos can be at most 30 seconds.', 'TOO_LONG');
    }
    storageKey = storage.store(tmpPath);
    const { mime, size, width, height, durationMs } = info;
    const out = await save(userId, { clientId, type: kind, text: caption, file: { mime, size, width, height, durationMs, storageKey } });
    kept = out.created;
    return result(out);
  } finally {
    if (storageKey && !kept) storage.remove(storageKey);
    fs.rm(tmpPath, { force: true }, () => {});
  }
};

// Erases stories with their views and files. Files go first, so an
// interrupted run finds the story again. Files kept as evidence stay.
const erase = async (stories) => {
  for (const s of stories) {
    const key = s.file?.storageKey;
    if (key && !(await Report.exists({ 'evidence.attachment.storageKey': key }))) storage.remove(key);
  }
  const ids = stories.map((s) => s._id);
  await StoryView.deleteMany({ storyId: { $in: ids } });
  await Story.deleteMany({ _id: { $in: ids } });
};

const deleteStory = async (userId, storyId) => {
  const story = await ownStory(userId, storyId);
  await erase([story]);
  await nudge(story);
};

// ---- replying and reporting

// Sends a reply (text) or a reaction (one emoji) as a message in the
// one-to-one chat with the author. The message says it was about a story but
// keeps nothing of the story itself.
const replyToStory = async (userId, storyId, { clientId, text, emoji } = {}) => {
  const story = await visibleToOther(userId, storyId);
  const reaction = emoji !== undefined && emoji !== null;
  if (reaction && !service.isEmoji(emoji)) throw bad('A reaction must be a single emoji.');
  const conv = await Conversation.findOne({ directKey: Conversation.directKeyFor(userId, story.authorId) }, { _id: 1 }).lean();
  return service.sendMessage(
    userId,
    String(conv._id),
    { clientId, text: reaction ? emoji : text },
    { story: { id: story._id, type: story.type, reaction } }
  );
};

const reportStory = async (userId, storyId, body = {}) => {
  const story = await visibleToOther(userId, storyId);
  return reports.createStoryReport(userId, story, body);
};

// ---- files and clean-up

// The file of a live story, for a checked signed link: { path, mime }.
const fileOf = async (storyId) => {
  const story = await Story.findOne({ _id: storyId, expiresAt: { $gt: new Date() } }, { file: 1 }).lean();
  return story?.file ? { path: storage.pathFor(story.file.storageKey), mime: story.file.mime } : null;
};

const purgeExpiredStories = async (now = Date.now()) => {
  let total = 0;
  for (;;) {
    const old = await Story.find({ expiresAt: { $lte: new Date(now) } }, { file: 1 }).limit(200).lean();
    if (!old.length) return total;
    await erase(old);
    total += old.length;
  }
};

const startStoryPurgeJob = (intervalMs = PURGE_EVERY_MS) => {
  const tick = () => purgeExpiredStories().catch((err) => console.error('Story purge failed:', err.name));
  const timer = setInterval(tick, intervalMs);
  timer.unref();
  setTimeout(tick, 30 * 1000).unref();
  return timer;
};

module.exports = {
  MAX_ACTIVE,
  MAX_VIDEO_BYTES,
  disk,
  listStories,
  postText,
  postFile,
  assertCanPost,
  deleteStory,
  viewStory,
  listViewers,
  getSettings,
  updateSettings,
  replyToStory,
  reportStory,
  fileOf,
  purgeExpiredStories,
  startStoryPurgeJob,
};
