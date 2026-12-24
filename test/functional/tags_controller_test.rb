require 'test_helper'

class TagsControllerTest < ActionController::TestCase
  def test_index_requires_login
    get :index
    assert_redirected_to login_url
  end

  def test_show_requires_login
    get :show, :id => 1
    assert_redirected_to login_url
  end

  def test_index_scopes_tags_to_family_user_ids
    user = User.new(:username => 'alice', :email => 'alice@example.com')
    user.id = 42
    user.stubs(:family_user_ids).returns([42, 43])
    @controller.stubs(:current_user).returns(user)

    Tag.expects(:find).with(
      :all,
      has_entries(
        :select => 'DISTINCT tags.*',
        :conditions => ['todos.user_id IN (?)', [42, 43]]
      )
    ).returns([])

    get :index
    assert_response :success
    assert_equal [], assigns(:tags)
  end

  def test_show_redirects_when_user_has_no_accessible_taggings
    user = User.new(:username => 'alice', :email => 'alice@example.com')
    user.id = 42
    user.stubs(:family_user_ids).returns([42])
    @controller.stubs(:current_user).returns(user)

    secret_tag = Tag.new(:name => 'francesco_secret')
    secret_tag.id = 186
    Tag.expects(:find).with('186').returns(secret_tag)
    Tagging.expects(:find).with(
      :all,
      has_entry(:conditions, ['taggings.tag_id = ? AND todos.user_id IN (?)', 186, [42]])
    ).returns([])

    get :show, :id => '186'
    assert_redirected_to tags_path
  end
end
