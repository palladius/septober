class TagsController < ApplicationController
  before_filter :login_required

  # List only tags attached to todos owned by the current user (or their family/sub-agents).
  def index
    user_ids = allowed_user_ids
    @tags = Tag.find(
      :all,
      :select => 'DISTINCT tags.*',
      :joins => "INNER JOIN taggings ON taggings.tag_id = tags.id INNER JOIN todos ON todos.id = taggings.taggable_id AND taggings.taggable_type = 'Todo'",
      :conditions => ['todos.user_id IN (?)', user_ids],
      :order => 'tags.name ASC'
    )
  end

  # Show taggings for a tag only on todos owned by the current user (or their family/sub-agents).
  # Redirects without exposing tag metadata if the user has no accessible taggings for this tag.
  def show
    user_ids = allowed_user_ids
    @tag = Tag.find(params[:id])
    @taggings = Tagging.find(
      :all,
      :joins => "INNER JOIN todos ON todos.id = taggings.taggable_id AND taggings.taggable_type = 'Todo'",
      :conditions => ['taggings.tag_id = ? AND todos.user_id IN (?)', @tag.id, user_ids]
    )
    if @taggings.empty?
      flash[:error] = "Tag not found or not accessible."
      redirect_to tags_path
    end
  rescue ActiveRecord::RecordNotFound
    flash[:error] = "Tag not found."
    redirect_to tags_path
  end

  private

  def allowed_user_ids
    current_user.respond_to?(:family_user_ids) ? current_user.family_user_ids : [current_user.id]
  end
end

