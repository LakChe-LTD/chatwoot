# https://developers.facebook.com/docs/whatsapp/cloud-api/calling
class Lakchelink::Calls::MetaClient
  class Error < StandardError
    attr_reader :code

    def initialize(message, code = nil)
      super(message)
      @code = code
    end
  end

  NO_PERMISSION = 138_006
  PERMISSION_REQUEST_LIMIT = 138_009
  TIMEOUT_SECONDS = 10

  pattr_initialize :channel

  # Returns WhatsApp's id for the new call
  def connect(recipient, sdp_offer)
    response = post('calls', action: 'connect', **recipient_params(recipient), session: { sdp_type: 'offer', sdp: sdp_offer })
    response.dig('calls', 0, 'id') || raise(Error, 'WhatsApp did not return a call id')
  end

  # Setting up the media before accepting avoids losing the first words of the call
  def accept(call_id, sdp_answer)
    session = { sdp_type: 'answer', sdp: sdp_answer }
    post('calls', action: 'pre_accept', call_id: call_id, session: session)
    post('calls', action: 'accept', call_id: call_id, session: session)
  end

  def reject(call_id)
    post('calls', action: 'reject', call_id: call_id)
  end

  def terminate(call_id)
    post('calls', action: 'terminate', call_id: call_id)
  end

  # Returns WhatsApp's id for the message that asks the customer
  def request_permission(recipient, body)
    response = post('messages', recipient_type: 'individual', **recipient_params(recipient), type: 'interactive',
                                interactive: { type: 'call_permission_request', action: { name: 'call_permission_request' }, body: { text: body } })
    response.dig('messages', 0, 'id')
  end

  def update_settings(calling)
    post('settings', calling: calling)
  end

  private

  def post(path, body)
    config = channel.provider_config
    response = HTTParty.post(
      "#{ENV.fetch('WHATSAPP_CLOUD_BASE_URL', 'https://graph.facebook.com')}/" \
      "#{GlobalConfigService.load('WHATSAPP_API_VERSION', 'v22.0')}/#{config['phone_number_id']}/#{path}",
      headers: channel.api_headers, body: { messaging_product: 'whatsapp', **body }.to_json, timeout: TIMEOUT_SECONDS
    )
    parsed = response.parsed_response.is_a?(Hash) ? response.parsed_response : {}
    return parsed if response.success?

    error = parsed['error'] || {}
    raise Error.new(error.dig('error_data', 'details') || error['message'] || "WhatsApp error #{response.code}", error['code'])
  rescue Timeout::Error, SocketError, SystemCallError, OpenSSL::SSL::SSLError => e
    raise Error, e.message
  end

  def recipient_params(identifier)
    identifier.to_s.match?(RegexHelper::WHATSAPP_BSUID_REGEX) ? { recipient: identifier } : { to: identifier }
  end
end
