# Swaps the Chatwoot name for ours as translations load, so the locale files stay
# identical to upstream and updates merge cleanly. X-Chatwoot-* headers are code, not brand text.
module LakchelinkTranslations
  def store_translations(locale, data, *options)
    super(locale, rebrand(data), *options)
  end

  private

  def rebrand(value)
    case value
    when String then value.gsub(/(?<!X-)(?<![A-Za-z0-9_])Chat[Ww]oot/, 'LakcheLink')
    when Hash then value.transform_values { |child| rebrand(child) }
    when Array then value.map { |child| rebrand(child) }
    else value
    end
  end
end

I18n::Backend::Simple.prepend(LakchelinkTranslations)
