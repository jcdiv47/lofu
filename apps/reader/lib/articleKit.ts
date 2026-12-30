import { StarterKit } from "nsh/base";

/**
 * The article's schema. Images stay inside their paragraphs: since nsh 0.12
 * they are blocks by default, which would split a sentence at each formula or
 * picture in it, and drop the link of a linked picture.
 */
export const articleKit = StarterKit.configure({ image: { inline: true } });
