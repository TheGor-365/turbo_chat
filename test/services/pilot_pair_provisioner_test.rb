# frozen_string_literal: true

require "test_helper"
require "minitest/mock"

class PilotPairProvisionerTest < ActiveSupport::TestCase
  include ActionMailer::TestHelper

  setup do
    @old = ENV.delete(PilotCohortAccess::ENV_KEY)
    [Message, Joinable, Participant, Room, User].each(&:delete_all)
  end

  teardown do
    ENV[PilotCohortAccess::ENV_KEY] = @old
  end

  test "one isolated pair in operator order without credentials or delivery" do
    assert_no_emails do
      setting = prepare_pair
      room_id, owner_id, customer_id = setting.split(":").map(&:to_i)
      owner = User.find(owner_id)
      customer = User.find(customer_id)
      assert_equal "jack@example.test", owner.email
      assert_equal "eric@example.test", customer.email
      assert_equal 2, User.count
      assert_equal 1, Room.count
      assert_equal 2, Participant.count
      assert_equal room_id, PilotCohortAccess.new(setting).existing_direct_room(customer, owner).id
      assert_not_equal owner.encrypted_password, customer.encrypted_password
      [owner, customer].each do |user|
        assert user.user?
        assert_nil user.reset_password_token
        assert_nil user.reset_password_sent_at
      end
      assert_raises(PilotPairProvisioner::Refused) { prepare_pair }
      assert_equal 2, User.count
    end
  end

  test "never adopt an existing account or room" do
    account = User.create!(email: "other@example.test", password: "fixture-password")
    assert_raises(PilotPairProvisioner::Refused) { prepare_pair }
    account.destroy!
    Room.create!(name: "Lobby", is_private: false)
    assert_raises(PilotPairProvisioner::Refused) { prepare_pair }
    assert_empty User.all
  end

  test "reject duplicate, header injection and even a malformed cohort" do
    ["jack@example.test", "eric@example.test\nBcc: third@example.test"].each do |email|
      assert_raises(PilotPairProvisioner::Refused) { prepare_pair(email) }
    end
    ENV[PilotCohortAccess::ENV_KEY] = ""
    assert_raises(PilotPairProvisioner::Refused) { prepare_pair }
    assert_empty User.all
  end

  test "failure creating the DM rolls back both accounts" do
    Room.stub(:create_private_room, ->(*) { raise PilotPairProvisioner::Refused }) do
      assert_raises(PilotPairProvisioner::Refused) { prepare_pair }
    end
    assert_empty User.all
    assert_empty Room.all
  end

  private

  def prepare_pair(customer = "eric@example.test")
    PilotPairProvisioner.call(owner_email: "Jack@example.test", customer_email: customer)
  end
end
