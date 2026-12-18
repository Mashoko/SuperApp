const mongoose = require('mongoose');

// Someone saw a story. Deleted with the story.
const storyViewSchema = new mongoose.Schema(
  {
    storyId: { type: mongoose.Schema.Types.ObjectId, ref: 'MessagingStory', required: true },
    userId: { type: mongoose.Schema.Types.ObjectId, ref: 'AppUser', required: true },
    // Whether the viewer shared read receipts at the time. If not, the author
    // is never told about this view, even if the viewer turns them on later.
    shown: { type: Boolean, required: true },
  },
  { timestamps: { createdAt: true, updatedAt: false } }
);

storyViewSchema.index({ storyId: 1, userId: 1 }, { unique: true });
storyViewSchema.index({ userId: 1, storyId: 1 });

module.exports = mongoose.models.MessagingStoryView || mongoose.model('MessagingStoryView', storyViewSchema);
