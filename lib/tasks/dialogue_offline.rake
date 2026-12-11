# frozen_string_literal: true

namespace :dialogue do
  desc "Process a bounded batch of explicitly scoped non-production offline simulations"
  task offline_tick: :environment do
    abort "Offline dialogue scope is disabled" unless AiWorkspace::DialogueOfflineScope.current
    result = AiWorkspace::DialogueOfflineWorker.new.run_batch!
    puts "Offline planning transitions: #{result.size}"
  end
end
