require 'rails_helper'

RSpec.describe Lakchelink::Calls::MetaClient do
  let(:channel) { instance_double(Channel::Whatsapp, provider_config: { 'phone_number_id' => '123' }, api_headers: {}) }
  let(:requests) { [] }

  def respond_with(success, body)
    response = instance_double(HTTParty::Response, success?: success, parsed_response: body, code: success ? 200 : 400)
    allow(HTTParty).to receive(:post) do |url, options|
      requests << [url, JSON.parse(options[:body])]
      response
    end
  end

  it 'prepares the media before accepting, with the same answer' do
    respond_with(true, { 'success' => true })
    described_class.new(channel).accept('wacid.1', 'v=0')

    expect(requests.map(&:first)).to all(end_with('/123/calls'))
    expect(requests.map { |_, body| body['action'] }).to eq(%w[pre_accept accept])
    expect(requests.map { |_, body| body['session'] }).to all(eq('sdp_type' => 'answer', 'sdp' => 'v=0'))
  end

  it 'calls a phone number or a WhatsApp user id' do
    respond_with(true, { 'calls' => [{ 'id' => 'wacid.2' }] })

    expect(described_class.new(channel).connect('237670000001', 'v=0')).to eq('wacid.2')
    described_class.new(channel).connect('CM.1234567890123456', 'v=0')
    expect(requests.map { |_, body| body.slice('to', 'recipient') }).to eq([{ 'to' => '237670000001' }, { 'recipient' => 'CM.1234567890123456' }])
  end

  it 'reports the WhatsApp error code' do
    respond_with(false, { 'error' => { 'code' => 138_006, 'message' => 'No permission' } })

    expect { described_class.new(channel).connect('237670000001', 'v=0') }
      .to raise_error(an_object_having_attributes(code: described_class::NO_PERMISSION, message: 'No permission'))
  end
end
