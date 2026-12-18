const mongoose = require('mongoose');

// A story: a text, photo or short video shown for 24 hours to people the
// author chats with. Who may see it is fixed when it is posted; blocks and
// suspensions apply at any time (see messaging/stories.js).

const TYPES = ['text', 'image', 'video'];
const COLORS = ['purple', 'teal', 'blue', 'green', 'red', 'slate'];
const AUDIENCES = ['chats', 'except', 'only'];
const MAX_TEXT = 700;

const storySchema = new mongoose.Schema(
  {
    authorId: { type: mongoose.Schema.Types.ObjectId, ref: 'AppUser', required: true },
    // Id the posting device made; a retried post returns the stored story.
    clientId: { type: String, required: true, maxlength: 64 },
    type: { type: String, enum: TYPES, required: true },
    // The text, or the caption of a photo or video.
    text: { type: String, maxlength: MAX_TEXT, default: null },
    // Background of a text story.
    color: { type: String, enum: COLORS, default: 'purple' },
    file: {
      type: new mongoose.Schema(
        {
          mime: { type: String, required: true },
          size: { type: Number, required: true },
          width: { type: Number, default: null },
          height: { type: Number, default: null },
          durationMs: { type: Number, default: null },
          storageKey: { type: String, required: true },
        },
        { _id: false }
      ),
      default: null,
    },
    // except: everyone the author chats with but these people. only: just them.
    audience: { type: String, enum: AUDIENCES, default: 'chats' },
    audienceIds: { type: [mongoose.Schema.Types.ObjectId], default: [] },
    expiresAt: { type: Date, required: true },
  },
  { timestamps: true }
);

storySchema.index({ authorId: 1, clientId: 1 }, { unique: true });
storySchema.index({ authorId: 1, expiresAt: 1 });
storySchema.index({ expiresAt: 1 });
storySchema.index({ 'file.storageKey': 1 });

const Story = mongoose.models.MessagingStory || mongoose.model('MessagingStory', storySchema);
Object.assign(Story, { TYPES, COLORS, AUDIENCES, MAX_TEXT });

module.exports = Story;
