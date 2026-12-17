require('dotenv').config({ path: require('path').join(__dirname, '..', '.env') });
const mongoose = require('mongoose');
const Conversation = require('../messaging/models/conversation.model');
const Message = require('../messaging/models/message.model');

// Marks, in every one-to-one chat, each member who has sent a message there.
// "People I chat with" privacy settings rely on this flag; chats from before
// it existed need it filled in once. Safe to run again.
const backfillSent = async () => {
  let updated = 0;
  for await (const conv of Conversation.find({ type: 'direct' }, { members: 1 }).lean().cursor()) {
    for (const m of conv.members) {
      if (m.sent) continue;
      if (!(await Message.exists({ conversationId: conv._id, senderId: m.userId, type: { $ne: 'system' } }))) continue;
      await Conversation.updateOne(
        { _id: conv._id },
        { $set: { 'members.$[m].sent': true } },
        { arrayFilters: [{ 'm.userId': m.userId }] }
      );
      updated += 1;
    }
  }
  return updated;
};

if (require.main === module) {
  mongoose
    .connect(process.env.MONGO_URI)
    .then(backfillSent)
    .then(async (n) => {
      await mongoose.disconnect();
      process.stdout.write(`members marked as having sent: ${n}\n`);
    })
    .catch((err) => {
      console.error(err.message);
      process.exit(1);
    });
}

module.exports = { backfillSent };
