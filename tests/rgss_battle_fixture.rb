# frozen_string_literal: true

# Loaded by --verify-battle. Set up the chapter entrance and its consumables
# after the real New Game command. A movement key still triggers Scene_Map's
# native encounter, autosave, battle music and troop setup.
module BattleVerificationFixture
  module TitleHook
    def command_new_game
      super
      $game_map.setup(5)
      $game_player.moveto(18, 47)
      $game_player.instance_variable_set(:@encounter_count, 1)
      $game_party.gain_item(13, 4)
      $game_party.gain_item(81, 4)
      raise "Missing forest encounter #2" unless $game_map.encounter_list.include?(2)

      $vs_troop_id = 2
      srand(1205)
      $game_map.autoplay
      $game_map.update
    end
  end

  module GraphicsHook
    def transition(*arguments)
      if defined?(Scene_Title) && !Scene_Title.ancestors.include?(TitleHook)
        Scene_Title.prepend(TitleHook)
      end
      super
    end
  end
end

Graphics.singleton_class.prepend(BattleVerificationFixture::GraphicsHook)
