require "minitest/autorun"

# 編集画面の「追加機能をまとめてオン」の対象範囲を確かめる
# Rails を起動しなくても `ruby -Itest test/lib/addon_bulk_toggle_view_test.rb` で動く
class AddonBulkToggleViewTest < Minitest::Test
  VIEW = File.read(File.expand_path("../../app/views/videos/edit.html.erb", __dir__), encoding: "UTF-8")

  def addon_block
    start = VIEW.index('<div class="addon-options" id="addon-options">')
    finish = VIEW.index("<%# /.addon-options %>")
    refute_nil start, "まとめてオンのまとまりがない"
    refute_nil finish, "まとまりの終わりの印がない"
    VIEW[start...finish]
  end

  def test_master_toggle_is_inside_block
    assert_includes addon_block, 'id="addon-master-toggle"'
    assert_includes addon_block, "追加機能をまとめてオン"
  end

  def test_addon_options_are_inside_block
    %i[gaze_calibration gaze_recalibrate_on_question confusion_button watch_complete_button record_gaze].each do |name|
      assert_includes addon_block, "form.check_box :#{name}", "#{name} がまとまりの外にある"
    end
  end

  def test_basic_settings_are_outside_block
    %i[is_private question_reveal_button question_popup].each do |name|
      refute_includes addon_block, "form.check_box :#{name}", "#{name} は対象外のはず"
    end
  end

  def test_master_toggle_is_not_a_form_field
    # name 属性がなければ送信されず、DBの値は個別のチェックだけで決まる
    tag = addon_block[/<input[^>]*id="addon-master-toggle"[^>]*>/]
    refute_nil tag
    refute_match(/\bname=/, tag)
  end

  def test_setup_is_called_from_initializer
    assert_match(/function initializeVideoEditor\(\) \{\n.*\n\s*setupAddonMasterToggle\(\);/, VIEW)
    assert_includes VIEW, "master.dataset.addonReady === '1'"
  end
end
