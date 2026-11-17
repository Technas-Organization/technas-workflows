# Test de l'envoi TestFlight borné (TechnasIosHelper#technas_envoyer_sur_testflight),
# sans fastlane ni réseau. Lancer : ruby scripts/test_helper_envoi_testflight.rb
#
# 🔴 17/11/2026 — Apple a répondu « Bad Gateway » à altool (BeautyGo, build client
# 3618337) ; altool n'a plus rien écrit ni rendu la main, et le job a tenu le Mac
# 5 h 50, jusqu'à la limite de 6 h de GitHub. `upload_to_testflight` est simulé :
# une tentative « pendue » attend un processus enfant (comme le PTY de fastlane
# attend altool, `Process.wait` dans son `ensure`) ou dort en Ruby (attente du
# traitement d'Apple). Ce qu'on teste : la tentative pendue est coupée, son enfant
# tué, et l'envoi rejoué ; une erreur franche n'est PAS rejouée ; deux tentatives
# pendues rendent une erreur claire au lieu de tenir le Mac.
require 'pty'

module FastlaneCore
  class Interface
    class FastlaneError < StandardError; end
  end

  module UI
    def self.user_error!(message)
      raise FastlaneCore::Interface::FastlaneError, message
    end

    def self.message(_texte); end

    def self.important(_texte); end
  end
end

require_relative '../fastlane/TechnasIosHelper'

class Lane
  include TechnasIosHelper

  attr_reader :appels, :enfants

  # `scenario` : une action par tentative — :enfant_pendu, :ruby_pendu,
  # :erreur_franche ou :ok.
  def initialize(*scenario)
    @scenario = scenario
    @appels = []
    @enfants = []
  end

  def upload_to_testflight(**options)
    @appels << options
    case @scenario[@appels.size - 1]
    when :enfant_pendu
      pid = Process.spawn('sleep', '600')
      @enfants << pid
      Process.wait(pid) # comme FastlanePty : on attend altool, qui ne rend pas la main
      raise FastlaneCore::Interface::FastlaneError, 'Error uploading ipa file'
    when :pty_pendu
      # La forme exacte de FastlanePty.spawn_with_pty (fastlane_core) : lecture
      # du PTY, puis `Process.wait` dans l'`ensure` — c'est là qu'altool tenait.
      PTY.spawn('sleep 600') do |sortie, _entree, pid|
        @enfants << pid
        begin
          sortie.each_line { |_ligne| nil }
        rescue Errno::EIO
          nil
        ensure
          begin
            Process.wait(pid)
          rescue Errno::ECHILD, PTY::ChildExited
            nil
          end
        end
      end
      raise FastlaneCore::Interface::FastlaneError, 'Error uploading ipa file'
    when :ruby_pendu
      sleep 600
    when :erreur_franche
      raise FastlaneCore::Interface::FastlaneError, 'The bundle version must be higher than the previously uploaded version.'
    else
      :envoye
    end
  end
end

# Sans le correctif, l'envoi ne rend JAMAIS la main (le `Process.wait` du PTY ne
# cède pas à `Timeout`) : le chien de garde tue alors les enfants du test et
# sort en échec, au lieu de laisser le test pendre comme le Mac le 17/11.
def borne(secondes = 20)
  chien = Thread.new do
    sleep secondes
    warn "❌ l'envoi n'a pas rendu la main en #{secondes} s : il tiendrait le Mac jusqu'à la limite du job."
    system('pkill', '-KILL', '-P', Process.pid.to_s)
    exit!(1)
  end
  yield
ensure
  chien&.kill
end

def vivant?(pid)
  Process.kill(0, pid)
  true
rescue Errno::ESRCH
  false
end

OPTIONS = { api_key: {}, skip_waiting_for_build_processing: true }.freeze
REGLAGE = { minutes: 1.0 / 60, grace: 1 }.freeze # une seconde par tentative

# 1. Altool pendu (enfant) à la 1re tentative : coupé, tué, rejoué.
lane = Lane.new(:enfant_pendu, :ok)
resultat = borne { lane.technas_envoyer_sur_testflight(OPTIONS, **REGLAGE) }
raise "attendu :envoye, reçu #{resultat.inspect}" unless resultat == :envoye
raise "attendu 2 tentatives, reçu #{lane.appels.size}" unless lane.appels.size == 2
raise 'les options doivent passer telles quelles' unless lane.appels.all? { |a| a == OPTIONS }
sleep 0.2
raise "l'altool pendu est resté vivant" if lane.enfants.any? { |pid| vivant?(pid) }

# 1 bis. Même chose derrière un PTY, comme fastlane lance altool.
lane = Lane.new(:pty_pendu, :ok)
raise 'altool pendu derrière un PTY non rejoué' unless borne { lane.technas_envoyer_sur_testflight(OPTIONS, **REGLAGE) } == :envoye
raise "attendu 2 tentatives, reçu #{lane.appels.size}" unless lane.appels.size == 2
sleep 0.2
raise "l'altool pendu derrière le PTY est resté vivant" if lane.enfants.any? { |pid| vivant?(pid) }

# 2. Attente pendue en Ruby (aucun enfant à tuer) : coupée quand même, rejouée.
lane = Lane.new(:ruby_pendu, :ok)
raise 'attente Ruby pendue non rejouée' unless borne { lane.technas_envoyer_sur_testflight(OPTIONS, **REGLAGE) } == :envoye
raise "attendu 2 tentatives, reçu #{lane.appels.size}" unless lane.appels.size == 2

# 3. Erreur franche d'Apple : PAS rejouée (un build déjà envoyé ne se renvoie pas).
lane = Lane.new(:erreur_franche, :ok)
begin
  borne { lane.technas_envoyer_sur_testflight(OPTIONS, **REGLAGE) }
  raise "l'erreur franche a été avalée"
rescue FastlaneCore::Interface::FastlaneError => e
  raise "message changé : #{e.message}" unless e.message.include?('bundle version')
end
raise "une erreur franche a été rejouée (#{lane.appels.size} tentatives)" unless lane.appels.size == 1

# 4. Deux tentatives pendues : erreur claire, le Mac est rendu.
lane = Lane.new(:enfant_pendu, :enfant_pendu, :ok)
begin
  borne { lane.technas_envoyer_sur_testflight(OPTIONS, **REGLAGE) }
  raise 'deux envois pendus ont réussi'
rescue FastlaneCore::Interface::FastlaneError => e
  raise "message peu clair : #{e.message}" unless e.message.include?('TestFlight') && e.message.include?('2 tentatives')
end
raise "attendu 2 tentatives, reçu #{lane.appels.size}" unless lane.appels.size == 2

# 5. Envoi normal : une tentative, rien de coupé.
lane = Lane.new(:ok)
raise 'envoi normal cassé' unless borne { lane.technas_envoyer_sur_testflight(OPTIONS, minutes: 20) } == :envoye
raise 'envoi normal rejoué' unless lane.appels.size == 1

# 6. La lane de publication passe par l'envoi borné, jamais par `upload_to_testflight` nu.
source = File.read(File.expand_path('../fastlane/TechnasIosHelper.rb', __dir__), encoding: 'UTF-8')
corps = source[/def technas_release_ios\(.*?\n  end\n/m] or raise 'technas_release_ios introuvable'
raise 'technas_release_ios appelle upload_to_testflight sans borne' if corps.include?('upload_to_testflight(')
raise "technas_release_ios n'appelle plus l'envoi borné" unless corps.include?('technas_envoyer_sur_testflight(')

# 7. Durée d'une tentative : 20 min sans attente du traitement, 90 avec, réglable.
lane = Lane.new
raise 'défaut sans attente' unless lane.technas_minutes_d_envoi_testflight(true) == 20
raise 'défaut avec attente' unless lane.technas_minutes_d_envoi_testflight(false) == 90
ENV['TECHNAS_ENVOI_TESTFLIGHT_MINUTES'] = '7'
raise 'réglage par variable' unless lane.technas_minutes_d_envoi_testflight(true) == 7
ENV.delete('TECHNAS_ENVOI_TESTFLIGHT_MINUTES')

puts '✅ envoi TestFlight borné : altool pendu coupé et rejoué, erreur franche non rejouée, Mac rendu.'
