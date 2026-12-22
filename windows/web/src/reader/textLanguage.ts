/** Whether text is written in Chinese: it has Han characters and is not Japanese or Korean. */
export function isChineseText(text: string): boolean {
  if (/[\p{Script=Hiragana}\p{Script=Katakana}\p{Script=Hangul}]/u.test(text)) return false;
  return /\p{Script=Han}/u.test(text);
}
