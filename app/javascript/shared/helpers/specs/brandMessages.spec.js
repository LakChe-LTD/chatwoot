import { brandMessages } from '../brandMessages';
import dashboardMessages from 'dashboard/i18n';

describe('brandMessages', () => {
  it('rebrands nested text, including names with a suffix', () => {
    expect(
      brandMessages({ A: { B: 'Login to Chatwoot' }, C: ['Chatwootissa', 1] })
    ).toEqual({ A: { B: 'Login to LakcheLink' }, C: ['LakcheLinkissa', 1] });
  });

  it('keeps headers, placeholders and the links the sign-up page replaces', () => {
    const text =
      'X-Chatwoot-Signature {latestChatwootVersion} https://www.chatwoot.com/terms';
    expect(brandMessages(text)).toBe(text);
  });

  it('shows our own address and widget settings', () => {
    expect(brandMessages('app.chatwoot.com/hc/docs')).toBe(
      `${window.location.host}/hc/docs`
    );
    expect(brandMessages('window.chatwootSettings = {}')).toBe(
      'window.lakchelinkSettings = {}'
    );
  });

  it('leaves no Chatwoot name in any dashboard language', () => {
    const text = JSON.stringify(
      Object.values(brandMessages(dashboardMessages))
    );
    expect(text.match(/(?<!X-|[A-Za-z0-9_])Chat[Ww]oot/g)).toBeNull();
  });
});
