-- +goose Up
-- Names are typed from memory: "lucia" has to find "Lúcia".
CREATE FUNCTION participation.plain(value text) RETURNS text LANGUAGE sql IMMUTABLE STRICT PARALLEL SAFE AS
$$SELECT translate(lower(value),'áàâãäåéèêëíìîïóòôõöúùûüçñ','aaaaaaeeeeiiiiooooouuuucn')$$;

-- +goose Down
DROP FUNCTION participation.plain(text);
